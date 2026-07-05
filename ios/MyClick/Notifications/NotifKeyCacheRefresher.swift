import Foundation
import CryptoKit
import os
import NotificationCryptoKit

/// Refreshes the wrapped-group-key cache the Notification Service Extension reads (ADR-0030).
@MainActor
final class NotifKeyCacheRefresher {

    private static let log = Logger(subsystem: "camera.myclick", category: "notif-cache")

    /// Coalesces concurrent refresh requests; a waiter that arrives mid-flight schedules a follow-up pass.
    private static var inFlightRefresh: Task<Void, Never>?
    private static var needsFollowUpRefresh = false

    private let api: ApiClient
    private let crypto: CryptoCore

    init(api: ApiClient = Backend.api, crypto: CryptoCore = Backend.crypto) {
        self.api = api
        self.crypto = crypto
    }

    /// Best-effort async refresh — safe from any call site after membership or key changes.
    nonisolated static func scheduleRefresh() {
        Task { @MainActor in
            await coalescedRefresh()
        }
    }

    /// Await a full cache refresh — use on Stream entry and before backgrounding so the NSE cache is
    /// populated before the device locks.
    nonisolated static func awaitRefresh() async {
        await coalescedRefresh()
    }

    /// Warm the NSE cache for every active streaming Click — blocks until each Click is written or fails
    /// loud. Use on Stream `.task` before display-cache-only warming (which never unwraps group keys).
    nonisolated static func warmCacheForStreamClicks(
        api: ApiClient = Backend.api,
        crypto: CryptoCore = Backend.crypto,
        syncHubFirst: Bool = true
    ) async {
        await waitForBootstrap(crypto: crypto, label: "warmCacheForStreamClicks")
        guard crypto.isBootstrapped else {
            let msg = "warmCacheForStreamClicks: crypto not bootstrapped"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return
        }
        guard NotifCache.appGroupContainerURL() != nil else {
            let msg = "warmCacheForStreamClicks: app group container unavailable"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return
        }
        let probeOK = NotifCache.writeProbeFile()
        if syncHubFirst, let accountID = await AuthServiceAccountIDProvider().currentAccountID() {
            await ClicksHubSyncCoordinator.shared.sync(accountID: accountID)
        }
        let rows: [MyClickRow]
        do {
            rows = try await api.listMyClicks()
        } catch {
            let msg = "warmCacheForStreamClicks: listMyClicks failed: \(error)"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return
        }
        let targets = rows.filter { $0.state == .active && $0.streamingEnabled }
        guard !targets.isEmpty else {
            let msg = "warmCacheForStreamClicks: no active streaming clicks (total active=\(rows.filter { $0.state == .active }.count))"
            Self.log.notice("\(msg, privacy: .public)")
            await recordFailure(msg)
            return
        }
        var warmed = 0
        for row in targets {
            if await warmCacheForClick(
                row.clickID,
                clickNameCiphertextBase64: row.nameCiphertextBase64,
                crypto: crypto) {
                warmed += 1
            }
        }
        if warmed > 0 {
            await recordSuccess(clickCount: warmed, probeOK: probeOK)
        } else {
            await recordFailure("warmCacheForStreamClicks: zero clicks warmed of \(targets.count) streaming target(s)")
        }
    }

    /// Fetch held group-key versions for one Click, persist wrapped keys, and verify the App Group file
    /// contains them. Returns `true` only when the on-disk cache exists and every held version is present.
    @discardableResult
    nonisolated static func warmCacheForClick(
        _ clickID: UUID,
        clickNameCiphertextBase64: String? = nil,
        crypto: CryptoCore = Backend.crypto
    ) async -> Bool {
        await waitForBootstrap(crypto: crypto, label: "warmCacheForClick")
        guard crypto.isBootstrapped else {
            let msg = "warmCacheForClick: crypto not bootstrapped click=\(clickID.uuidString)"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return false
        }
        guard NotifCache.appGroupContainerURL() != nil else {
            let msg = "warmCacheForClick: app group container unavailable click=\(clickID.uuidString)"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return false
        }
        NotificationKey.ensureAccessibleAfterFirstUnlock()
        _ = NotifCache.reapplyProtectionIfPresent()

        let heldVersions = await resolveHeldVersions(forClick: clickID, crypto: crypto)
        guard !heldVersions.isEmpty else {
            let wrapCount = (try? await Backend.api.fetchMyGroupKeyWraps(clickID: clickID).count) ?? -1
            let msg = "warmCacheForClick: zero held versions click=\(clickID.uuidString) wrapRows=\(wrapCount)"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return false
        }
        persistHeldVersions(heldVersions, clickID: clickID, clickNameCiphertextBase64: clickNameCiphertextBase64)

        let exists = NotifCache.fileExistsOnDisk()
        let cached = heldVersions.allSatisfy {
            NotifCache.entry(clickID: clickID, groupKeyVersionID: $0.versionID) != nil
        }
        if !exists || !cached {
            let msg = "warmCacheForClick: verify FAILED click=\(clickID.uuidString) exists=\(exists) cached=\(cached) path=\(NotifCache.pathFingerprint())"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return false
        }
        Self.log.notice(
            "warmCacheForClick: ok click=\(clickID.uuidString, privacy: .public) versions=\(heldVersions.count, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
        )
        return true
    }

    /// Resolve held group-key versions for NSE cache warm — tries the multi-version path, then the
    /// singular newest-held path (the path the working feat/live-notifications-push-a refresh used).
    nonisolated private static func resolveHeldVersions(
        forClick clickID: UUID,
        crypto: CryptoCore
    ) async -> [GroupKeyVersionRef] {
        if let all = try? await crypto.allHeldGroupKeyVersions(forClick: clickID), !all.isEmpty {
            return all
        }
        if let newest = try? await crypto.heldGroupKeyVersion(forClick: clickID) {
            Self.log.notice(
                "resolveHeldVersions: allHeld empty — using heldGroupKeyVersion click=\(clickID.uuidString, privacy: .public) gkv=\(newest.versionID.uuidString, privacy: .public)"
            )
            return [newest]
        }
        return []
    }

    /// Eagerly cache one or more held group-key versions immediately after a successful unwrap (Stream,
    /// roster decrypt, etc.). Writes synchronously on the caller's thread so the App Group file exists
    /// before the user can background or lock the device.
    nonisolated static func cacheHeldVersions(
        _ versions: [GroupKeyVersionRef],
        clickID: UUID,
        clickNameCiphertextBase64: String? = nil
    ) {
        guard !versions.isEmpty else { return }
        persistHeldVersions(versions, clickID: clickID, clickNameCiphertextBase64: clickNameCiphertextBase64)
    }

    /// DEBUG / Settings manual warm — sync hub, warm all streaming clicks, return a human readout.
    nonisolated static func warmNowForSettings() async -> String {
        await warmCacheForStreamClicks(syncHubFirst: true)
        let total = NotifCache.read().entries.count
        let exists = NotifCache.fileExistsOnDisk()
        let path = NotifCache.pathFingerprint()
        let probe = FileManager.default.fileExists(atPath: NotifCache.probeFileURL()?.path ?? "")
        return "cache entries=\(total) exists=\(exists) path=\(path) warm.ok=\(probe)"
    }

    private static func coalescedRefresh() async {
        if inFlightRefresh != nil {
            needsFollowUpRefresh = true
            await inFlightRefresh?.value
            if needsFollowUpRefresh {
                needsFollowUpRefresh = false
                await coalescedRefresh()
            }
            return
        }
        needsFollowUpRefresh = false
        let task = Task { @MainActor in
            await NotifKeyCacheRefresher().refresh()
        }
        inFlightRefresh = task
        await task.value
        inFlightRefresh = nil
        if needsFollowUpRefresh {
            needsFollowUpRefresh = false
            await coalescedRefresh()
        }
    }

    /// Synchronous App Group write — safe from Stream decrypt threads; must not hop through MainActor.
    nonisolated private static func persistHeldVersions(
        _ versions: [GroupKeyVersionRef],
        clickID: UUID,
        clickNameCiphertextBase64: String?
    ) {
        guard Backend.crypto.isBootstrapped else {
            Self.log.error(
                "persistHeldVersions: crypto not bootstrapped — skip click=\(clickID.uuidString, privacy: .public)"
            )
            return
        }
        guard NotifCache.appGroupContainerURL() != nil else {
            Self.log.error(
                "persistHeldVersions: app group container unavailable — skip click=\(clickID.uuidString, privacy: .public)"
            )
            return
        }
        NotificationKey.ensureAccessibleAfterFirstUnlock()
        _ = NotifCache.reapplyProtectionIfPresent()

        let notifPublicKey: P256.KeyAgreement.PublicKey
        do {
            notifPublicKey = try NotificationKey.loadOrCreatePublicKey()
        } catch {
            Self.log.error(
                "persistHeldVersions: notification key load/create failed: \(String(describing: error), privacy: .public)"
            )
            return
        }

        var entries: [NotifCacheEntry] = []
        for gkv in versions {
            do {
                let wrapped = try KeyWrap.wrap(gkv.key.symmetricKey, under: notifPublicKey)
                entries.append(NotifCacheEntry(
                    clickID: clickID,
                    groupKeyVersionID: gkv.versionID,
                    wrappedGroupKeyB64: wrapped.base64EncodedString(),
                    clickNameCiphertextB64: clickNameCiphertextBase64))
            } catch {
                Self.log.notice(
                    "persistHeldVersions: wrap failed for click \(clickID, privacy: .public) gkv \(gkv.versionID, privacy: .public): \(String(describing: error), privacy: .public)"
                )
            }
        }
        guard !entries.isEmpty else {
            Self.log.error(
                "persistHeldVersions: zero entries after wrap click=\(clickID.uuidString, privacy: .public)"
            )
            return
        }
        let wrote = NotifCache.upsert(entries)
        if !wrote {
            Self.log.error(
                "persistHeldVersions: upsert FAILED click=\(clickID.uuidString, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
            )
        }
        let total = NotifCache.read().entries.count
        Self.log.notice(
            "cacheHeldVersions: upserted \(entries.count, privacy: .public) for click \(clickID.uuidString, privacy: .public); write \(wrote ? "ok" : "FAILED", privacy: .public); total=\(total, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
        )
    }

    nonisolated private static func waitForBootstrap(crypto: CryptoCore, label: String, maxAttempts: Int = 100) async {
        for attempt in 0..<maxAttempts where !crypto.isBootstrapped {
            if attempt == maxAttempts - 1 {
                Self.log.error("\(label, privacy: .public): crypto still not bootstrapped after \(maxAttempts * 100, privacy: .public)ms")
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    nonisolated private static func recordFailure(_ message: String) async {
        await MainActor.run { NotifCacheWarmDiagnostics.shared.recordFailure(message) }
    }

    nonisolated private static func recordSuccess(clickCount: Int, probeOK: Bool) async {
        await MainActor.run {
            NotifCacheWarmDiagnostics.shared.recordSuccess(
                clickCount: clickCount,
                pathFP: NotifCache.pathFingerprint(),
                probeOK: probeOK)
        }
    }

    func refresh() async {
        guard crypto.isBootstrapped else {
            Self.log.notice("refresh: crypto not bootstrapped — leaving cache as-is")
            return
        }

        NotificationKey.ensureAccessibleAfterFirstUnlock()
        _ = NotifCache.reapplyProtectionIfPresent()

        let notifPublicKey: P256.KeyAgreement.PublicKey
        do {
            notifPublicKey = try NotificationKey.loadOrCreatePublicKey()
        } catch {
            Self.log.error("refresh: notification key load/create failed: \(String(describing: error), privacy: .public)")
            return
        }

        let rows: [MyClickRow]
        do {
            rows = try await api.listMyClicks()
        } catch {
            Self.log.notice("refresh: listMyClicks failed — leaving cache as-is: \(String(describing: error), privacy: .public)")
            return
        }

        let activeRows = rows.filter { $0.state == .active }
        var entries: [NotifCacheEntry] = []
        for row in activeRows {
            do {
                let heldVersions = await Self.resolveHeldVersions(forClick: row.clickID, crypto: crypto)
                guard !heldVersions.isEmpty else { continue }
                for gkv in heldVersions {
                    let wrapped = try KeyWrap.wrap(gkv.key.symmetricKey, under: notifPublicKey)
                    entries.append(NotifCacheEntry(
                        clickID: row.clickID,
                        groupKeyVersionID: gkv.versionID,
                        wrappedGroupKeyB64: wrapped.base64EncodedString(),
                        clickNameCiphertextB64: row.nameCiphertextBase64))
                }
            } catch {
                Self.log.notice("refresh: skipping click \(row.clickID, privacy: .public): \(String(describing: error), privacy: .public)")
                continue
            }
        }

        if entries.isEmpty, !activeRows.isEmpty {
            Self.log.notice(
                "refresh: zero cache entries for \(activeRows.count, privacy: .public) active click(s) — leaving cache as-is; path=\(NotifCache.pathFingerprint(), privacy: .public) exists=\(NotifCache.fileExistsOnDisk(), privacy: .public)"
            )
            for row in activeRows where row.streamingEnabled {
                _ = await Self.warmCacheForClick(
                    row.clickID,
                    clickNameCiphertextBase64: row.nameCiphertextBase64,
                    crypto: crypto)
            }
            return
        }

        let wrote = NotifCache.upsert(entries)
        let total = NotifCache.read().entries.count
        #if DEBUG
        let gkvSummary = entries.map { "\($0.clickID.uuidString)/\($0.groupKeyVersionID.uuidString)" }
            .joined(separator: ", ")
        Self.log.notice(
            "refresh: cached \(entries.count, privacy: .public) entry(ies) [\(gkvSummary, privacy: .public)]; write \(wrote ? "ok" : "FAILED", privacy: .public); total=\(total, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
        )
        #else
        Self.log.notice(
            "refresh: cached \(entries.count, privacy: .public) click key(s); write \(wrote ? "ok" : "FAILED", privacy: .public); total=\(total, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
        )
        #endif
    }
}
