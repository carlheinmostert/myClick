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
    /// Rolling newest-first blob ids per Click — survives lock/unlock; not sent to widget while locked.
    private var recentBlobIDsByClick: [UUID: [String]] = [:]
    private var isDeviceLocked = false
    private var pushToStartObserver: Task<Void, Never>?
    private var activityUpdatesObserver: Task<Void, Never>?

    private init() {
        observeDeviceLock()
        startPushToStartTokenObserver()
        startActivityUpdatesObserver()
        Task {
            await resumeExistingActivities()
            await LiveActivityTokenRegistrar.shared.ensureRegisteredIfPossible()
        }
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
        let blobID = poke.blobID.uuidString
        if await Self.storeThumbnailIfPossible(poke: poke) != nil {
            appendRecentBlob(blobID, for: poke.clickID)
        }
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
                Task { @MainActor in
                    self?.isDeviceLocked = false
                    await self?.resumeExistingActivities()
                    await self?.backfillThumbnailsForUnlock()
                }
            }
    }

    private func makeContentState(
        photoCount: Int,
        clickName: String,
        clickID: UUID
    ) -> StreamLiveActivityAttributes.ContentState {
        let recentIDs = availableRecentBlobIDs(for: clickID)
        let mayShowThumbs = !isDeviceLocked && !recentIDs.isEmpty
        return StreamLiveActivityAttributes.ContentState(
            photoCount: photoCount,
            clickName: clickName,
            showThumbnail: mayShowThumbs,
            recentBlobIDs: mayShowThumbs ? recentIDs : [])
    }

    private func availableRecentBlobIDs(for clickID: UUID) -> [String] {
        let candidates = recentBlobIDsByClick[clickID] ?? []
        let available = StreamLiveActivityThumbnailStore.availableBlobIDs(from: candidates)
        if available != candidates {
            recentBlobIDsByClick[clickID] = available
        }
        return Array(available.prefix(StreamLiveActivityConstants.maxRecentThumbnails))
    }

    @discardableResult
    private func appendRecentBlob(_ blobID: String, for clickID: UUID) -> [String] {
        var list = recentBlobIDsByClick[clickID] ?? []
        list.removeAll { $0 == blobID }
        list.insert(blobID, at: 0)
        if list.count > StreamLiveActivityConstants.maxRecentThumbnails {
            list = Array(list.prefix(StreamLiveActivityConstants.maxRecentThumbnails))
        }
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

    private func backfillThumbnailsForUnlock() async {
        for (clickID, tracked) in trackedByClick {
            var recentIDs = availableRecentBlobIDs(for: clickID)
            if recentIDs.isEmpty {
                recentIDs = await Self.fetchAndStoreRecentThumbnails(for: clickID)
                if !recentIDs.isEmpty {
                    recentBlobIDsByClick[clickID] = recentIDs
                }
            }
            guard !recentIDs.isEmpty else { continue }
            var state = tracked.activity.content.state
            state.showThumbnail = true
            state.recentBlobIDs = recentIDs
            await tracked.activity.update(ActivityContent(state: state, staleDate: nil))
            trackedByClick[clickID] = tracked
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
            await backfillThumbnailsForUnlock()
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
    private static func fetchAndStoreRecentThumbnails(for clickID: UUID) async -> [String] {
        guard Backend.crypto.isBootstrapped else { return [] }

        let client = SupabaseStreamRelayApiClient(
            clickWorld: [],
            captureWorld: [],
            currentGroupKeyVersionID: { _ in nil },
            crypto: Backend.crypto)
        guard let page = try? await client.listStream(clickID: clickID, side: .inbound, cursor: nil) else {
            return []
        }

        let displayCache = StreamDisplayCacheStore.openDefault()
        var stored: [String] = []
        let thumbMaxPixel = 512

        for entry in page.entries.prefix(StreamLiveActivityConstants.maxRecentThumbnails) {
            let blobID = entry.id.uuidString
            if StreamLiveActivityThumbnailStore.availableBlobIDs(from: [blobID]).contains(blobID) {
                stored.append(blobID)
                continue
            }

            var jpeg: Data?
            if let displayCache,
               let cached = try? displayCache.read(entry.id, now: Date(), liveVersion: entry.version) {
                jpeg = cached
            } else if let ref = try? await client.fetchStreamBlobCiphertext(blobID: entry.id),
                      let decrypted = ref.decryptedJPEG {
                jpeg = decrypted
            }

            guard var jpeg,
                  let url = StreamLiveActivityThumbnailStore.thumbnailURL(blobID: blobID) else {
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
            }
        }

        return stored
    }
}
