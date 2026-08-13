import ActivityKit
import CryptoKit
import Foundation
import NotificationCryptoKit
import os
import UIKit

/// ADR-0029 Flavor C — start/update/end the per-Click Live Activity tile on Stream pokes.
@MainActor
final class StreamLiveActivityManager {
    static let shared = StreamLiveActivityManager()

    private static let log = Logger(subsystem: "camera.myclick", category: "live-activity")

    private struct TrackedActivity {
        var activity: Activity<StreamLiveActivityAttributes>
        var quietEndTask: Task<Void, Never>?
        var updateTokenTask: Task<Void, Never>?
        /// The moment this tile's quiet gap runs out (A73). Held here as well as in the App Group file so
        /// every content update can carry it as `staleDate` without a disk read, and so the in-memory tile
        /// and the durable record cannot describe different deadlines.
        var quietEndDeadline: Date
    }

    private var trackedByClick: [UUID: TrackedActivity] = [:]
    /// Rolling newest-first blob ids per Click — mirrored to App Group JSON; not sent to widget while locked.
    private var recentBlobIDsByClick: [UUID: [String]] = [:]
    private var isDeviceLocked = false
    private var pushToStartObserver: Task<Void, Never>?
    private var activityUpdatesObserver: Task<Void, Never>?

    private init() {
        recentBlobIDsByClick = LiveActivityRecentBlobCache.loadAllByClick()
        observeDeviceLock()
        startPushToStartTokenObserver()
        startActivityUpdatesObserver()
        Task {
            await resumeExistingActivities()
            await LiveActivityTokenRegistrar.shared.ensureRegisteredIfPossible()
        }
    }

    /// Persist poke blob id (newest-first) even when Live Activity update is deferred — e.g. locked
    /// background fetch before burst threshold or before ActivityKit adopts push-to-start.
    func recordStreamPokeMetadata(_ poke: StreamPokePayload) {
        appendRecentBlob(poke.blobID.uuidString, for: poke.clickID)
    }

    func handleStreamPoke(_ poke: StreamPokePayload) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            Self.log.notice("handleStreamPoke: Live Activities disabled by user")
            return
        }
        guard poke.count >= StreamLiveActivityConstants.burstThreshold else {
            Self.log.debug("handleStreamPoke: count \(poke.count, privacy: .public) below burst threshold")
            return
        }

        // A73 (repair) — PUSH THE GAP OUT FIRST, BEFORE ANYTHING CAN DECIDE THIS TILE IS STALE.
        //
        // This poke IS the evidence that the Click is live. The arm used to sit below the adopt, so on the first
        // poke of a process the adopt ran against the PREVIOUS run's deadline — and a tile the app had not
        // touched for longer than a gap, while the server kept feeding it by Live Activity push (which needs no
        // app at all), was retired by the very poke that was about to update it. The tile the user was looking
        // at vanished at the moment a new photo arrived on it.
        //
        // Arming here also starts the gap from when the poke ARRIVED rather than from after the thumbnail
        // decrypt below, which is the more honest of the two anyway.
        let deadline = armQuietEnd(for: poke.clickID)

        // Push-to-start may have created the tile while we were backgrounded; adopt it before update/start.
        await resumeExistingActivities()

        let clickName = Self.resolveClickName(clickID: poke.clickID, gkvID: poke.gkvID) ?? ""
        if !clickName.isEmpty {
            LiveActivityClickNameCache.remember(clickID: poke.clickID, name: clickName)
        }

        // Record newest blob id even while locked (ids only) so unlock backfill + Island order survive suspension.
        let blobID = poke.blobID.uuidString
        appendRecentBlob(blobID, for: poke.clickID)
        _ = await Self.storeThumbnailIfPossible(poke: poke)

        let content = makeContentState(
            photoCount: poke.count,
            clickName: clickName,
            clickID: poke.clickID)

        if var tracked = trackedByClick[poke.clickID] {
            tracked.quietEndDeadline = deadline
            await tracked.activity.update(ActivityContent(state: content, staleDate: deadline))
            trackedByClick[poke.clickID] = tracked
            // AFTER the entry is back in the map: `scheduleQuietEnd` parks the task ON that entry, so
            // scheduling into a gap where it is absent would orphan a task nothing can cancel.
            scheduleQuietEnd(for: poke.clickID, after: StreamLiveActivityConstants.quietGapSeconds)
            return
        }

        let attributes = StreamLiveActivityAttributes(clickID: poke.clickID.uuidString)
        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: content, staleDate: deadline),
                pushType: .token)
            var tracked = TrackedActivity(activity: activity, quietEndTask: nil, updateTokenTask: nil,
                                          quietEndDeadline: deadline)
            tracked.updateTokenTask = observeUpdateToken(activity: activity, clickID: poke.clickID)
            trackedByClick[poke.clickID] = tracked
            scheduleQuietEnd(for: poke.clickID, after: StreamLiveActivityConstants.quietGapSeconds)
            Self.log.notice("started Live Activity for click \(poke.clickID.uuidString, privacy: .public)")
        } catch {
            LiveActivityQuietEndCache.remove(clickID: poke.clickID)
            Self.log.error("Activity.request failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func endActivity(clickID: UUID) async {
        guard let tracked = trackedByClick.removeValue(forKey: clickID) else { return }
        recentBlobIDsByClick.removeValue(forKey: clickID)
        LiveActivityRecentBlobCache.remove(clickID: clickID)
        // A73 — the deadline dies with the tile it describes. Left behind, it would be read back on a later
        // launch against a DIFFERENT tile for the same Click and retire that one on sight.
        LiveActivityQuietEndCache.remove(clickID: clickID)
        tracked.quietEndTask?.cancel()
        tracked.updateTokenTask?.cancel()
        let final = StreamLiveActivityAttributes.ContentState(
            photoCount: tracked.activity.content.state.photoCount,
            clickName: tracked.activity.content.state.clickName,
            showThumbnail: false,
            recentBlobIDs: [])
        await tracked.activity.end(
            ActivityContent(state: final, staleDate: nil),
            dismissalPolicy: .default)
    }

    private func observeDeviceLock() {
        isDeviceLocked = !UIApplication.shared.isProtectedDataAvailable
        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
            object: nil,
            queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.isDeviceLocked = true
                    await self?.stripThumbnailsForLock()
                }
            }
        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main) { [weak self] _ in
                Task(priority: .userInitiated) { @MainActor in
                    await self?.handleProtectedDataBecameAvailable()
                }
            }
    }

    private func handleProtectedDataBecameAvailable() async {
        isDeviceLocked = false
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "LAUnlockBackfill") {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        defer {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
            }
        }
        await resumeExistingActivities()
        await backfillThumbnailsForUnlock(fastPathOnly: false)
    }

    private func makeContentState(
        photoCount: Int,
        clickName: String,
        clickID: UUID
    ) -> StreamLiveActivityAttributes.ContentState {
        let recentIDs = orderedRecentBlobIDs(for: clickID)
        let onDisk = StreamLiveActivityThumbnailStore.availableBlobIDs(from: recentIDs)
        let complete = !recentIDs.isEmpty && onDisk.count == recentIDs.count  // every tracked thumb is on disk
        let mayShowThumbs = !isDeviceLocked && complete
        return StreamLiveActivityAttributes.ContentState(
            photoCount: photoCount,
            clickName: clickName,
            showThumbnail: mayShowThumbs,
            recentBlobIDs: mayShowThumbs ? recentIDs : [])
    }

    /// Newest-first ids for widget content state. Preserves order even when JPEGs are still loading
    /// (placeholders render in collage / Island until files land).
    private func orderedRecentBlobIDs(for clickID: UUID) -> [String] {
        if recentBlobIDsByClick[clickID] == nil {
            recentBlobIDsByClick[clickID] = LiveActivityRecentBlobCache.recentBlobIDs(for: clickID)
        }
        let list = recentBlobIDsByClick[clickID] ?? []
        return Array(list.prefix(StreamLiveActivityConstants.maxRecentThumbnails))
    }

    /// Blob ids with JPEGs on disk — used to decide whether unlock backfill must fetch.
    private func missingThumbnailBlobIDs(for clickID: UUID) -> [String] {
        let candidates = orderedRecentBlobIDs(for: clickID)
        let onDisk = Set(StreamLiveActivityThumbnailStore.availableBlobIDs(from: candidates))
        return candidates.filter { !onDisk.contains($0) }
    }

    @discardableResult
    private func appendRecentBlob(_ blobID: String, for clickID: UUID) -> [String] {
        let list = LiveActivityRecentBlobCache.prepend(
            blobID: blobID,
            for: clickID,
            maxCount: StreamLiveActivityConstants.maxRecentThumbnails)
        recentBlobIDsByClick[clickID] = list
        return list
    }

    private func stripThumbnailsForLock() async {
        for (clickID, tracked) in trackedByClick {
            var state = tracked.activity.content.state
            guard state.showThumbnail || !state.recentBlobIDs.isEmpty else { continue }
            state.showThumbnail = false
            state.recentBlobIDs = []
            // Carry the EXISTING deadline (A73). Locking is not a poke and must not push the gap out; passing
            // nil here would instead clear the staleDate the system is already holding, so a phone locked at
            // minute fourteen would lose the one signal that works with the app gone.
            await tracked.activity.update(
                ActivityContent(state: state, staleDate: tracked.quietEndDeadline))
            trackedByClick[clickID] = tracked
        }
    }

    private func applyUnlockedThumbnailState(
        clickID: UUID,
        tracked: inout TrackedActivity,
        recentIDs: [String]
    ) async {
        let onDisk = StreamLiveActivityThumbnailStore.availableBlobIDs(from: recentIDs)
        // Only a COMPLETE set reveals — never flip the tile to a partial collage.
        guard !recentIDs.isEmpty, onDisk.count == recentIDs.count else { return }
        var state = tracked.activity.content.state
        state.showThumbnail = true
        state.recentBlobIDs = recentIDs
        // Unlocking is not a poke either — carry the deadline rather than clearing it (A73).
        await tracked.activity.update(ActivityContent(state: state, staleDate: tracked.quietEndDeadline))
        trackedByClick[clickID] = tracked
    }

    private func backfillThumbnailsForUnlock(fastPathOnly: Bool) async {
        for (clickID, var tracked) in trackedByClick {
            var recentIDs = orderedRecentBlobIDs(for: clickID)

            // Fast path: only flip the widget to a collage when the COMPLETE tracked set is on disk —
            // never show empty placeholder boxes or a partial/dripping collage. If not all are cached
            // yet, the fetch path below fills them.
            let onDisk = StreamLiveActivityThumbnailStore.availableBlobIDs(from: recentIDs)
            if !recentIDs.isEmpty && onDisk.count == recentIDs.count {
                await applyUnlockedThumbnailState(clickID: clickID, tracked: &tracked, recentIDs: recentIDs)
            }

            if fastPathOnly { continue }

            let missing = missingThumbnailBlobIDs(for: clickID)
            if !missing.isEmpty || recentIDs.isEmpty {
                let fetched = await Self.fetchAndStoreRecentThumbnails(
                    for: clickID,
                    preferredBlobIDs: recentIDs)
                if !fetched.isEmpty {
                    recentBlobIDsByClick[clickID] = fetched
                    LiveActivityRecentBlobCache.replace(
                        blobIDs: fetched,
                        for: clickID,
                        maxCount: StreamLiveActivityConstants.maxRecentThumbnails)
                    recentIDs = fetched
                }
                // Recompute on-disk after the fetch — only reveal the tile if the FULL set is now staged;
                // otherwise leave it as name+count.
                let onDiskAfterFetch = StreamLiveActivityThumbnailStore.availableBlobIDs(from: recentIDs)
                if !recentIDs.isEmpty && onDiskAfterFetch.count == recentIDs.count {
                    await applyUnlockedThumbnailState(clickID: clickID, tracked: &tracked, recentIDs: recentIDs)
                }
            }
        }
    }

    private func startPushToStartTokenObserver() {
        guard #available(iOS 17.2, *) else { return }
        pushToStartObserver?.cancel()
        pushToStartObserver = Task {
            for await tokenData in Activity<StreamLiveActivityAttributes>.pushToStartTokenUpdates {
                let tokenHex = tokenData.map { String(format: "%02x", $0) }.joined()
                await LiveActivityTokenRegistrar.shared.handlePushToStartToken(tokenHex)
            }
        }
    }

    /// Observe Live Activities started remotely (push-to-start) so we can register update tokens.
    private func startActivityUpdatesObserver() {
        activityUpdatesObserver?.cancel()
        activityUpdatesObserver = Task { [weak self] in
            for await activity in Activity<StreamLiveActivityAttributes>.activityUpdates {
                await self?.adoptPushStartedActivity(activity)
            }
        }
    }

    /// Adopt any running Live Activity the app did not start locally (push-to-start path).
    private func resumeExistingActivities() async {
        let live = Activity<StreamLiveActivityAttributes>.activities
        // A73 — prune first. A tile ended by the SYSTEM (its lifetime cap) or swiped away by the user never
        // runs through `endActivity`, so its deadline is never cleared there and the file would only grow.
        // ActivityKit's own list is the authority on what still exists.
        LiveActivityQuietEndCache.retain(only: Set(live.compactMap { UUID(uuidString: $0.attributes.clickID) }))
        for activity in live {
            await adoptPushStartedActivity(activity)
        }
    }

    private func adoptPushStartedActivity(_ activity: Activity<StreamLiveActivityAttributes>) async {
        guard let clickID = UUID(uuidString: activity.attributes.clickID) else { return }

        if recentBlobIDsByClick[clickID] == nil {
            recentBlobIDsByClick[clickID] = LiveActivityRecentBlobCache.recentBlobIDs(for: clickID)
        }

        if var tracked = trackedByClick[clickID] {
            if tracked.activity.id != activity.id {
                // Duplicate tile for this Click (a second push-to-start racing before the update token
                // registers, or an app local-start alongside a push-start). End the incoming duplicate
                // immediately so only the already-tracked tile survives — one tile per Click.
                await activity.end(
                    ActivityContent(state: activity.content.state, staleDate: nil),
                    dismissalPolicy: .immediate)
                return
            }
            if tracked.updateTokenTask == nil {
                tracked.updateTokenTask = observeUpdateToken(activity: activity, clickID: clickID)
                trackedByClick[clickID] = tracked
            }
            return
        }

        // A73 — adopt against the deadline the LAST run wrote down. `resumeQuietEnd` may end this tile
        // outright, so the tracked entry (and its deadline, which `resumeQuietEnd` may correct) goes in first.
        var tracked = TrackedActivity(
            activity: activity, quietEndTask: nil, updateTokenTask: nil,
            quietEndDeadline: LiveActivityQuietEndCache.deadline(for: clickID)
                ?? Date().addingTimeInterval(StreamLiveActivityConstants.quietGapSeconds))
        tracked.updateTokenTask = observeUpdateToken(activity: activity, clickID: clickID)
        trackedByClick[clickID] = tracked
        await resumeQuietEnd(for: clickID)
        guard trackedByClick[clickID] != nil else {
            Self.log.notice(
                "adopted and immediately retired stale tile for click \(clickID.uuidString, privacy: .public)")
            return
        }
        await backfillClickNameIfNeeded(for: clickID, activity: activity)
        if !isDeviceLocked {
            await backfillThumbnailsForUnlock(fastPathOnly: false)
        }
        Self.log.notice(
            "adopted push-started Live Activity for click \(clickID.uuidString, privacy: .public)")
    }

    /// Push-to-start leaves `clickName` empty in content-state; hydrate from the App Group cache.
    private func backfillClickNameIfNeeded(
        for clickID: UUID,
        activity: Activity<StreamLiveActivityAttributes>
    ) async {
        var state = activity.content.state
        guard state.clickName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let resolved = Self.resolveClickName(clickID: clickID, gkvID: nil), !resolved.isEmpty else {
            return
        }
        state.clickName = resolved
        // Naming a tile is not a poke — carry whatever deadline it is already running against (A73).
        await activity.update(
            ActivityContent(state: state, staleDate: trackedByClick[clickID]?.quietEndDeadline))
        if var tracked = trackedByClick[clickID] {
            tracked.activity = activity
            trackedByClick[clickID] = tracked
        }
    }

    /// Push this Click's quiet-gap deadline out to a full gap from now and WRITE IT DOWN (A73).
    ///
    /// Persisting is the whole point. The timer below is an optimisation for the case where the app happens
    /// to still be running when the gap runs out; the file is what survives the case that actually happens,
    /// which is the app being suspended and then terminated with the tile still up. Scheduling is left to the
    /// caller because `scheduleQuietEnd` parks its task on the `trackedByClick` entry, which on the start path
    /// does not exist yet.
    @discardableResult
    private func armQuietEnd(for clickID: UUID) -> Date {
        let deadline = Date().addingTimeInterval(StreamLiveActivityConstants.quietGapSeconds)
        LiveActivityQuietEndCache.setDeadline(deadline, for: clickID)
        return deadline
    }

    /// Retire a tile the app did NOT arm in this process, against the deadline the last run wrote down (A73).
    ///
    /// This is the path that used to be the bug. It called `scheduleQuietEnd` unconditionally, which armed a
    /// FRESH fifteen minutes — so a tile already three hours stale got another quarter of an hour every time
    /// the user opened the app, and opening the app was the one thing that could have cleared it.
    private func resumeQuietEnd(for clickID: UUID) async {
        let stored = LiveActivityQuietEndCache.deadline(for: clickID)
        // A73 (repair) — THE FILE IS NOT THE ONLY EVIDENCE. Whatever this run has already armed for this Click
        // — most importantly a poke that landed moments ago — is newer than anything a previous process wrote
        // down, and retiring a tile against a stale record while a fresh photo is arriving on it is the exact
        // thing this path must never do. Later wins; see `StreamQuietEndPlan.decide(storedDeadline:...)`.
        switch StreamQuietEndPlan.decide(storedDeadline: stored,
                                         inProcessDeadline: trackedByClick[clickID]?.quietEndDeadline,
                                         now: Date(),
                                         gap: StreamLiveActivityConstants.quietGapSeconds) {
        case .endNow:
            Self.log.notice(
                "quiet gap already elapsed for click \(clickID.uuidString, privacy: .public) — ending on resume")
            await endActivity(clickID: clickID)
        case .wait(let remaining):
            if stored == nil {
                // Nothing durable was ever recorded (push-to-start before this app had run, or a pruned
                // entry). Record one now so the NEXT launch can reconcile rather than guess again.
                let deadline = Date().addingTimeInterval(remaining)
                LiveActivityQuietEndCache.setDeadline(deadline, for: clickID)
                trackedByClick[clickID]?.quietEndDeadline = deadline
            }
            scheduleQuietEnd(for: clickID, after: remaining)
        }
    }

    /// Arm the in-process timer that retires this tile in `interval` seconds, replacing any previous one.
    ///
    /// It is deliberately no longer the ONLY thing standing between a tile and the Lock Screen — see
    /// `armQuietEnd`. `interval` is a parameter rather than the constant because the resume path arms what is
    /// LEFT of a gap that started in an earlier process, not a whole one.
    @discardableResult
    private func scheduleQuietEnd(for clickID: UUID, after interval: TimeInterval) -> Task<Void, Never> {
        trackedByClick[clickID]?.quietEndTask?.cancel()
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, interval) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.endActivity(clickID: clickID)
        }
        trackedByClick[clickID]?.quietEndTask = task
        return task
    }

    private func observeUpdateToken(activity: Activity<StreamLiveActivityAttributes>, clickID: UUID) -> Task<Void, Never> {
        Task {
            for await tokenData in activity.pushTokenUpdates {
                let tokenHex = tokenData.map { String(format: "%02x", $0) }.joined()
                await LiveActivityTokenRegistrar.shared.handleUpdateToken(
                    tokenHex,
                    clickID: clickID,
                    activityID: activity.id)
            }
        }
    }

    private static func resolveClickName(clickID: UUID, gkvID: UUID?) -> String? {
        let resolved = StreamLiveActivityNameResolver.resolve(clickID: clickID, groupKeyVersionID: gkvID)
        if let resolved, !resolved.isEmpty {
            LiveActivityClickNameCache.remember(clickID: clickID, name: resolved)
        }
        return resolved
    }

    private static func storeThumbnailIfPossible(poke: StreamPokePayload) async -> String? {
        guard let entry = NotifCache.entry(clickID: poke.clickID, groupKeyVersionID: poke.gkvID),
              let notifPriv = NotificationKey.privateKeyIfPresent(),
              let wrappedGroupKey = Data(base64Encoded: entry.wrappedGroupKeyB64, options: .ignoreUnknownCharacters),
              let groupKey = try? NotificationCryptoKit.KeyWrap.unwrap(wrappedGroupKey, with: notifPriv),
              let jpeg = await downloadAndOpen(poke: poke, groupKey: groupKey) else {
            return nil
        }

        defer {
            var buffer = jpeg
            buffer.resetBytes(in: 0..<buffer.count)
        }

        guard let url = StreamLiveActivityThumbnailStore.thumbnailURL(blobID: poke.blobID.uuidString) else {
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication] as Data.WritingOptions)
            return poke.blobID.uuidString
        } catch {
            log.notice("thumbnail write failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func downloadAndOpen(poke: StreamPokePayload, groupKey: SymmetricKey) async -> Data? {
        guard let url = URL(string: poke.signedURL),
              let wrapped = Data(base64Encoded: poke.wrappedBlobKeyB64, options: .ignoreUnknownCharacters) else {
            return nil
        }
        do {
            let (ciphertext, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            let contentKey = try NotificationCryptoKit.BlobCrypto.unwrap(wrapped, under: groupKey)
            return try NotificationCryptoKit.BlobCrypto.open(ciphertext, with: contentKey)
        } catch {
            return nil
        }
    }

    /// Push-to-start on a locked phone suppresses Flavor A, so no local thumbs exist until unlock.
    /// List the inbound stream window, reuse the display cache when warm, and write collage JPEGs.
    /// Returns blob ids **newest-first** (matches `LiveActivityRecentBlobCache.newestFirstContract`).
    private static func fetchAndStoreRecentThumbnails(
        for clickID: UUID,
        preferredBlobIDs: [String] = []
    ) async -> [String] {
        guard Backend.crypto.isBootstrapped else { return preferredBlobIDs }

        let client = SupabaseStreamRelayApiClient(
            clickWorld: [],
            captureWorld: [],
            currentGroupKeyVersionID: { _ in nil },
            crypto: Backend.crypto)
        guard let page = try? await client.listStream(clickID: clickID, side: .inbound, cursor: nil) else {
            return preferredBlobIDs
        }

        // listStream sorts uploadedAt descending (newest first). Merge with persisted poke order so a
        // just-arrived blob stays at index 0 even if list_stream lags by one publish.
        var orderedIDs: [String] = []
        var seen = Set<String>()
        for id in preferredBlobIDs {
            guard seen.insert(id).inserted else { continue }
            orderedIDs.append(id)
        }
        for entry in page.entries {
            let id = entry.id.uuidString
            guard seen.insert(id).inserted else { continue }
            orderedIDs.append(id)
            if orderedIDs.count >= StreamLiveActivityConstants.maxRecentThumbnails { break }
        }
        orderedIDs = Array(orderedIDs.prefix(StreamLiveActivityConstants.maxRecentThumbnails))

        let displayCache = StreamDisplayCacheStore.openDefault()
        var stored: [String] = []
        let thumbMaxPixel = 512

        for blobID in orderedIDs {
            if StreamLiveActivityThumbnailStore.availableBlobIDs(from: [blobID]).contains(blobID) {
                stored.append(blobID)
                continue
            }

            guard let blobUUID = UUID(uuidString: blobID) else { continue }
            let entry = page.entries.first { $0.id == blobUUID }

            var jpeg: Data?
            if let entry,
               let displayCache,
               let cached = try? displayCache.read(blobUUID, now: Date(), liveVersion: entry.version) {
                jpeg = cached
            } else if let ref = try? await client.fetchStreamBlobCiphertext(
                        blobID: blobUUID, knownClickID: entry?.clickID),
                      let decrypted = ref.decryptedJPEG {
                jpeg = decrypted
            }

            guard var jpeg,
                  let url = StreamLiveActivityThumbnailStore.thumbnailURL(blobID: blobID) else {
                stored.append(blobID)
                continue
            }

            if let down = await StreamViewModel.downsampledJPEG(jpeg: jpeg, maxPixel: CGFloat(thumbMaxPixel)) {
                jpeg = down
            }

            defer {
                var buffer = jpeg
                buffer.resetBytes(in: 0..<buffer.count)
            }

            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try jpeg.write(
                    to: url,
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication] as Data.WritingOptions)
                stored.append(blobID)
            } catch {
                log.notice("unlock thumb write failed: \(error.localizedDescription, privacy: .public)")
                stored.append(blobID)
            }
        }

        return stored
    }
}
