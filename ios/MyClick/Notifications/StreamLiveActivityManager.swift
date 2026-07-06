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
    }

    private var trackedByClick: [UUID: TrackedActivity] = [:]
    /// Rolling newest-first blob ids per Click — mirrored to App Group JSON; not sent to widget while locked.
    private var recentBlobIDsByClick: [UUID: [String]] = [:]
    private var isDeviceLocked = false
    private var pushToStartObserver: Task<Void, Never>?
    private var activityUpdatesObserver: Task<Void, Never>?

    /// EXPERIMENTAL spike (feat/la-unlock-probe-reveal): file name of the NSFileProtectionComplete
    /// "unlock probe" the widget reads as a lock oracle. Lives at
    /// `<appGroupContainer>/la-unlock-probe`. A `.complete` file is unreadable while the device is
    /// locked, so the LA extension can test lock state purely by whether it can read this file.
    private static let unlockProbeFileName = "la-unlock-probe"

    private init() {
        recentBlobIDsByClick = LiveActivityRecentBlobCache.loadAllByClick()
        observeDeviceLock()
        startPushToStartTokenObserver()
        startActivityUpdatesObserver()
        Task {
            // Seed the unlock probe on launch only if we are already unlocked (a `.complete` write
            // while locked would fail); the widget cannot reveal the collage until the probe exists.
            if !self.isDeviceLocked {
                Self.writeUnlockProbe()
            }
            await resumeExistingActivities()
            await LiveActivityTokenRegistrar.shared.ensureRegisteredIfPossible()
        }
    }

    /// EXPERIMENTAL spike (feat/la-unlock-probe-reveal). Best-effort write of a 1-byte
    /// NSFileProtectionComplete file to `<appGroupContainer>/la-unlock-probe`. This is a lock
    /// oracle: a `.complete` file is readable ONLY while the device is unlocked, so the LA widget
    /// tests lock state by whether it can read the probe. Never throws.
    static func writeUnlockProbe() {
        guard let container = NotifCache.appGroupContainerURL() else { return }
        let url = container.appendingPathComponent(unlockProbeFileName)
        try? FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        try? Data([1]).write(to: url, options: [.completeFileProtection])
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
            await tracked.activity.update(ActivityContent(state: content, staleDate: nil))
            scheduleQuietEnd(for: poke.clickID)
            trackedByClick[poke.clickID] = tracked
            return
        }

        let attributes = StreamLiveActivityAttributes(clickID: poke.clickID.uuidString)
        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: content, staleDate: nil),
                pushType: .token)
            var tracked = TrackedActivity(activity: activity, quietEndTask: nil, updateTokenTask: nil)
            tracked.updateTokenTask = observeUpdateToken(activity: activity, clickID: poke.clickID)
            trackedByClick[poke.clickID] = tracked
            scheduleQuietEnd(for: poke.clickID)
            Self.log.notice("started Live Activity for click \(poke.clickID.uuidString, privacy: .public)")
        } catch {
            Self.log.error("Activity.request failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func endActivity(clickID: UUID) async {
        guard let tracked = trackedByClick.removeValue(forKey: clickID) else { return }
        recentBlobIDsByClick.removeValue(forKey: clickID)
        LiveActivityRecentBlobCache.remove(clickID: clickID)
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
        // EXPERIMENTAL spike (feat/la-unlock-probe-reveal): device just unlocked — (re)write the
        // NSFileProtectionComplete probe so the widget's next render can read it and reveal the collage.
        Self.writeUnlockProbe()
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
        let mayShowThumbs = !isDeviceLocked && !recentIDs.isEmpty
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
            await tracked.activity.update(ActivityContent(state: state, staleDate: nil))
            trackedByClick[clickID] = tracked
        }
    }

    private func applyUnlockedThumbnailState(
        clickID: UUID,
        tracked: inout TrackedActivity,
        recentIDs: [String]
    ) async {
        guard !recentIDs.isEmpty else { return }
        var state = tracked.activity.content.state
        state.showThumbnail = true
        state.recentBlobIDs = recentIDs
        await tracked.activity.update(ActivityContent(state: state, staleDate: nil))
        trackedByClick[clickID] = tracked
    }

    private func backfillThumbnailsForUnlock(fastPathOnly: Bool) async {
        for (clickID, var tracked) in trackedByClick {
            var recentIDs = orderedRecentBlobIDs(for: clickID)

            // Fast path: push known ids to the widget immediately (placeholders OK) so collage / Island
            // flip within ~1s of Face ID even when JPEG fetch continues in the background.
            if !recentIDs.isEmpty {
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
        for activity in Activity<StreamLiveActivityAttributes>.activities {
            await adoptPushStartedActivity(activity)
        }
    }

    private func adoptPushStartedActivity(_ activity: Activity<StreamLiveActivityAttributes>) async {
        guard let clickID = UUID(uuidString: activity.attributes.clickID) else { return }

        if recentBlobIDsByClick[clickID] == nil {
            recentBlobIDsByClick[clickID] = LiveActivityRecentBlobCache.recentBlobIDs(for: clickID)
        }

        if var tracked = trackedByClick[clickID] {
            if tracked.updateTokenTask == nil {
                tracked.updateTokenTask = observeUpdateToken(activity: activity, clickID: clickID)
                trackedByClick[clickID] = tracked
            }
            return
        }

        var tracked = TrackedActivity(activity: activity, quietEndTask: nil, updateTokenTask: nil)
        tracked.updateTokenTask = observeUpdateToken(activity: activity, clickID: clickID)
        trackedByClick[clickID] = tracked
        scheduleQuietEnd(for: clickID)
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
        await activity.update(ActivityContent(state: state, staleDate: nil))
        if var tracked = trackedByClick[clickID] {
            tracked.activity = activity
            trackedByClick[clickID] = tracked
        }
    }

    @discardableResult
    private func scheduleQuietEnd(for clickID: UUID) -> Task<Void, Never> {
        trackedByClick[clickID]?.quietEndTask?.cancel()
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(StreamLiveActivityConstants.quietGapSeconds * 1_000_000_000))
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
            } else if let ref = try? await client.fetchStreamBlobCiphertext(blobID: blobUUID),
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
