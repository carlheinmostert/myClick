import Foundation
import CryptoKit
import os
import NotificationCryptoKit

/// Refreshes the wrapped-group-key cache the Notification Service Extension reads (ADR-0030).
@MainActor
final class NotifKeyCacheRefresher {

    private static let log = Logger(subsystem: "camera.myclick", category: "notif-cache")

    /// Coalesces concurrent refresh requests so a slow early refresh cannot clobber a later good write.
    private static var inFlightRefresh: Task<Void, Never>?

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

    private static func coalescedRefresh() async {
        if let existing = inFlightRefresh {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            await NotifKeyCacheRefresher().refresh()
        }
        inFlightRefresh = task
        await task.value
        inFlightRefresh = nil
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
                "refresh: zero cache entries for \(activeRows.count, privacy: .public) active click(s) — leaving cache as-is"
            )
            return
        }

        let wrote = NotifCache.replaceAll(with: entries)
        #if DEBUG
        let gkvSummary = entries.map { "\($0.clickID.uuidString.prefix(8))/\($0.groupKeyVersionID.uuidString.prefix(8))" }
            .joined(separator: ", ")
        Self.log.notice(
            "refresh: cached \(entries.count, privacy: .public) entry(ies) [\(gkvSummary, privacy: .public)]; write \(wrote ? "ok" : "FAILED", privacy: .public)"
        )
        #else
        Self.log.notice("refresh: cached \(entries.count, privacy: .public) click key(s); write \(wrote ? "ok" : "FAILED", privacy: .public)")
        #endif
    }
}
