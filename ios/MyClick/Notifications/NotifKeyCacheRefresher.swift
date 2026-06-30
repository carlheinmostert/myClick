import Foundation
import CryptoKit
import os
import NotificationCryptoKit

/// Refreshes the wrapped-group-key cache the Notification Service Extension reads (ADR-0030,
/// PROTOCOL.md §12).
///
/// THE BRIDGE. A Notification Service Extension is a SEPARATE process, and the Secure-Enclave identity
/// key can never be shared with it (an Enclave key's keychain access group is fixed at creation). So the
/// NSE cannot recover a Click's group key the normal way. This refresher closes that gap on the APP
/// side: for each of the user's Clicks it recovers the held group key via the existing `CryptoCore`
/// path (the only step that touches the Enclave identity key — and it stays here, in the app, never in
/// the extension), wraps that group key under the device-local NOTIFICATION keypair's PUBLIC half, and
/// writes `{ clickID, groupKeyVersionID, wrappedGroupKey, clickNameCiphertext }` into the file-protected
/// App Group container. The NSE later unwraps with the notification keypair's private half.
///
/// WHEN TO RUN. On launch, on group-key rotation, and on membership change — any moment the set of
/// Clicks the user holds keys for could have changed. Each run REBUILDS the whole cache (a full replace),
/// so a Click the user has left simply drops out.
///
/// POSTURE. The cached group key is at REST only as ciphertext under the notification keypair; the
/// CryptoCore / identity key stay in the app and never enter the extension. The cache file carries
/// `NSFileProtectionComplete` + excluded-from-backup (see `NotifCache`). This is the honest posture
/// change vs the old "nothing new persisted" line — recorded in PROTOCOL.md §12 + ADR-0030.
///
/// FAIL-SOFT. The cache is a CONVENIENCE: an absent or stale cache only degrades a push to a generic
/// "N new photos" notification. So every step here is best-effort — a Click whose key can't be recovered
/// is skipped (logged), never fatal; a write failure is logged and the run returns.
@MainActor
final class NotifKeyCacheRefresher {

    private static let log = Logger(subsystem: "camera.myclick", category: "notif-cache")

    private let api: ApiClient
    private let crypto: CryptoCore

    init(api: ApiClient = Backend.api, crypto: CryptoCore = Backend.crypto) {
        self.api = api
        self.crypto = crypto
    }

    /// Rebuild the whole wrapped-group-key cache from the user's current Clicks. Idempotent and
    /// fail-soft: safe to call on every launch / rotation / membership-change seam. A no-op (writes an
    /// empty cache) if the account holds no streaming-relevant Clicks or the crypto isn't bootstrapped.
    func refresh() async {
        // The notification keypair's PUBLIC key — minted on first use into the shared keychain group, so
        // the NSE's private-half read later succeeds. A keychain failure here is fatal only to the cache
        // (logged, then we bail) — never to the app.
        let notifPublicKey: P256.KeyAgreement.PublicKey
        do {
            notifPublicKey = try NotificationKey.loadOrCreatePublicKey()
        } catch {
            Self.log.error("refresh: notification key load/create failed: \(String(describing: error), privacy: .public)")
            return
        }

        // The user's Clicks. A failure (offline, not provisioned) leaves the cache untouched — better a
        // slightly stale cache (which only ever degrades to a generic notification) than an empty one.
        let rows: [MyClickRow]
        do {
            rows = try await api.listMyClicks()
        } catch {
            Self.log.notice("refresh: listMyClicks failed — leaving cache as-is: \(String(describing: error), privacy: .public)")
            return
        }

        var entries: [NotifCacheEntry] = []
        for row in rows {
            // Only ACTIVE memberships hold a live group key; pending/left/removed do not.
            guard row.state == .active else { continue }
            do {
                guard let gkv = try await crypto.heldGroupKeyVersion(forClick: row.clickID) else {
                    // Not a key-holder for this Click (e.g. an authenticated-only role) — nothing to cache.
                    continue
                }
                // Wrap the recovered group key under the notification keypair's public half. This is the
                // ONLY new at-rest artefact (ADR-0030): the group key, useless without the device-local
                // notification private key.
                let wrapped = try KeyWrap.wrap(gkv.key.symmetricKey, under: notifPublicKey)
                entries.append(NotifCacheEntry(
                    clickID: row.clickID,
                    groupKeyVersionID: gkv.versionID,
                    wrappedGroupKeyB64: wrapped.base64EncodedString(),
                    // The Click-name ciphertext is already opaque (sealed under the group key) — pass it
                    // straight through so the NSE can name the Click without the server ever seeing a name.
                    clickNameCiphertextB64: row.nameCiphertextBase64))
            } catch {
                // One un-recoverable Click never blanks the rest — skip it (logged), keep going.
                Self.log.notice("refresh: skipping click \(row.clickID, privacy: .public): \(String(describing: error), privacy: .public)")
                continue
            }
        }

        let wrote = NotifCache.replaceAll(with: entries)
        Self.log.notice("refresh: cached \(entries.count, privacy: .public) click key(s); write \(wrote ? "ok" : "FAILED", privacy: .public)")
    }
}
