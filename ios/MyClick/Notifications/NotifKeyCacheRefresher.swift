import Foundation
import CryptoKit
import os
import NotificationCryptoKit

/// Refreshes the wrapped-group-key cache the Notification Service Extension reads (ADR-0030).
@MainActor
final class NotifKeyCacheRefresher {

    private static let log = Logger(subsystem: "camera.myclick", category: "notif-cache")

    private let api: ApiClient
    private let crypto: CryptoCore

    init(api: ApiClient = Backend.api, crypto: CryptoCore = Backend.crypto) {
        self.api = api
        self.crypto = crypto
    }

    /// Best-effort async refresh — safe from any call site after membership or key changes.
    nonisolated static func scheduleRefresh() {
        Task { @MainActor in
            await NotifKeyCacheRefresher().refresh()
        }
    }

    func refresh() async {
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

        var entries: [NotifCacheEntry] = []
        for row in rows {
            guard row.state == .active else { continue }
            do {
                guard let gkv = try await crypto.heldGroupKeyVersion(forClick: row.clickID) else {
                    continue
                }
                let wrapped = try KeyWrap.wrap(gkv.key.symmetricKey, under: notifPublicKey)
                entries.append(NotifCacheEntry(
                    clickID: row.clickID,
                    groupKeyVersionID: gkv.versionID,
                    wrappedGroupKeyB64: wrapped.base64EncodedString(),
                    clickNameCiphertextB64: row.nameCiphertextBase64))
            } catch {
                Self.log.notice("refresh: skipping click \(row.clickID, privacy: .public): \(String(describing: error), privacy: .public)")
                continue
            }
        }

        let wrote = NotifCache.replaceAll(with: entries)
        Self.log.notice("refresh: cached \(entries.count, privacy: .public) click key(s); write \(wrote ? "ok" : "FAILED", privacy: .public)")
    }
}
