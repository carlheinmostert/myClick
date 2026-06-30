import Foundation
import CryptoKit
import Security

/// The device-local NOTIFICATION KEYPAIR (ADR-0030, PROTOCOL.md §12).
///
/// A fresh P-256 keypair minted into a SHARED keychain access group so BOTH the app and the
/// Notification Service Extension can reference it. This is the crux of the crypto bridge: the
/// Secure-Enclave identity key CANNOT be shared with the NSE (an Enclave key's access group is fixed
/// at creation and can never move into a shared group for existing users), so the NSE cannot recover a
/// Click's group key the normal way. Instead the app caches each group key wrapped under THIS key's
/// public half, and the NSE unwraps with the private half on a cold push.
///
/// The private half is a SOFTWARE P-256 key (not Enclave-bound) — it must be, because the key has to be
/// usable from a second process via a shared access group, which an Enclave key is not. The raw private
/// key bytes are stored as a device-only, non-synchronisable generic-password keychain item in the
/// shared access group, accessible after first unlock (so the NSE can read it when a push arrives while
/// the device is unlocked — lock-screen preview hiding is handled natively by iOS, not here).
///
/// SECURITY NOTE: this key only ever wraps Click group keys that are ALREADY cached at rest in the App
/// Group container. It does not expand the trust surface beyond that cache — see ADR-0030 for the
/// posture analysis (the rejected purist alternative was minting the identity key under a shared group,
/// which fails for existing users).
public enum NotificationKey {
    public enum KeyError: Error, Equatable {
        case keychainStore(OSStatus)
        case keychainRead(OSStatus)
        case malformedRepresentation
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: NotifIdentifiers.notificationKeyService,
            kSecAttrAccount as String: NotifIdentifiers.notificationKeyAccount,
            kSecAttrAccessGroup as String: NotifIdentifiers.keychainAccessGroup,
        ]
    }

    /// The PUBLIC key, for the app-side refresher to wrap group keys under. Loads-or-creates the
    /// keypair on first use.
    public static func loadOrCreatePublicKey() throws -> P256.KeyAgreement.PublicKey {
        try loadOrCreate().publicKey
    }

    /// The PRIVATE key, for the NSE to unwrap a cached group key with. Returns `nil` when the keypair
    /// has never been minted (the app hasn't run its refresher yet) — the NSE then delivers a generic
    /// notification (fail-safe), never crashes.
    public static func privateKeyIfPresent() -> P256.KeyAgreement.PrivateKey? {
        try? read()
    }

    /// Load the existing keypair or mint and persist a fresh one. App-side only mints; the NSE only
    /// ever reads (via `privateKeyIfPresent`).
    public static func loadOrCreate() throws -> P256.KeyAgreement.PrivateKey {
        if let existing = try read() { return existing }
        let key = P256.KeyAgreement.PrivateKey()
        try persist(key)
        return key
    }

    private static func persist(_ key: P256.KeyAgreement.PrivateKey) throws {
        // Idempotent write: delete any prior item in the shared group, then add. No exception-driven
        // control flow.
        SecItemDelete(baseQuery() as CFDictionary)
        var attrs = baseQuery()
        // After-first-unlock (NOT WhenUnlocked) so the NSE can read the key to assemble a thumbnail when
        // a push lands on an unlocked-since-boot device; device-only, never synced to iCloud Keychain.
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attrs[kSecAttrSynchronizable as String] = false
        attrs[kSecValueData as String] = key.rawRepresentation
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyError.keychainStore(status) }
    }

    private static func read() throws -> P256.KeyAgreement.PrivateKey? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw KeyError.malformedRepresentation }
            do {
                return try P256.KeyAgreement.PrivateKey(rawRepresentation: data)
            } catch {
                throw KeyError.malformedRepresentation
            }
        case errSecItemNotFound:
            return nil
        default:
            throw KeyError.keychainRead(status)
        }
    }

    /// Best-effort removal — used by tests for isolation.
    public static func deleteForTesting() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}
