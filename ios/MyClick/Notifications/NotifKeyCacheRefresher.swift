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
        crypto: CryptoCore = Backend.crypto
    ) async {
        guard crypto.isBootstrapped else {
            Self.log.error("warmCacheForStreamClicks: crypto not bootstrapped")
            return
        }
        guard NotifCache.fileURL() != nil else {
            Self.log.error("warmCacheForStreamClicks: app group container unavailable")
            return
        }
        let rows: [MyClickRow]
        do {
            rows = try await api.listMyClicks()
        } catch {
            Self.log.error(
                "warmCacheForStreamClicks: listMyClicks failed: \(String(describing: error), privacy: .public)"
            )
            return
        }
        let targets = rows.filter { $0.state == .active && $0.streamingEnabled }
        guard !targets.isEmpty else {
            Self.log.notice("warmCacheForStreamClicks: no active streaming clicks")
            return
        }
        for row in targets {
            _ = await warmCacheForClick(
                row.clickID,
                clickNameCiphertextBase64: row.nameCiphertextBase64,
                crypto: crypto)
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
        guard crypto.isBootstrapped else {
            Self.log.error("warmCacheForClick: crypto not bootstrapped click=\(clickID.uuidString, privacy: .public)")
            return false
        }
        guard NotifCache.fileURL() != nil else {
            Self.log.error(
                "warmCacheForClick: app group container unavailable click=\(clickID.uuidString, privacy: .public)"
            )
            return false
        }
        NotificationKey.ensureAccessibleAfterFirstUnlock()
        _ = NotifCache.reapplyProtectionIfPresent()

        let heldVersions: [GroupKeyVersionRef]
        do {
            heldVersions = try await crypto.allHeldGroupKeyVersions(forClick: clickID)
        } catch {
            Self.log.error(
                "warmCacheForClick: fetch held versions failed click=\(clickID.uuidString, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            return false
        }
        guard !heldVersions.isEmpty else {
            Self.log.error(
                "warmCacheForClick: zero held versions click=\(clickID.uuidString, privacy: .public)"
            )
            return false
        }
        persistHeldVersions(heldVersions, clickID: clickID, clickNameCiphertextBase64: clickNameCiphertextBase64)

        let exists = NotifCache.fileExistsOnDisk()
        let cached = heldVersions.allSatisfy {
            NotifCache.entry(clickID: clickID, groupKeyVersionID: $0.versionID) != nil
        }
        if !exists || !cached {
            Self.log.error(
                "warmCacheForClick: verify FAILED click=\(clickID.uuidString, privacy: .public) exists=\(exists, privacy: .public) cached=\(cached, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
            )
            return false
        }
        Self.log.notice(
            "warmCacheForClick: ok click=\(clickID.uuidString, privacy: .public) versions=\(heldVersions.count, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
        )
        return true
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
        guard NotifCache.fileURL() != nil else {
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
                let heldVersions = try await crypto.allHeldGroupKeyVersions(forClick: row.clickID)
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
            // Bootstrap race or transient unwrap failure — never wipe a good cache another refresh wrote.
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
