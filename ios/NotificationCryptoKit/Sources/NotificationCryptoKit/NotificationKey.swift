import Foundation
import CryptoKit
import Security

/// Device-local notification keypair (ADR-0030). Software P-256 key in the shared keychain access group.
///
/// The private half is stored as a device-only generic-password item with
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so the NSE can read it after first unlock.
/// We do **not** tag items with `kSecAttrAccessGroup` in queries — both the app and NSE declare
/// `camera.myclick.shared` as their default keychain group in entitlements (IdentityKeyStore pattern).
/// Explicit access-group tags fail with `errSecMissingEntitlement` (-34018) on some signing configs
/// even when the default group from entitlements works.
public enum NotificationKey {
    public enum KeyError: Error, Equatable {
        case keychainStore(OSStatus)
        case keychainRead(OSStatus)
        case malformedRepresentation
    }

    private static let afterFirstUnlock = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

    /// Base query for the notification key item. Omits `kSecAttrAccessGroup` so reads/writes use the
    /// entitlement default (`camera.myclick.shared` for app + NSE).
    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: NotifIdentifiers.notificationKeyService,
            kSecAttrAccount as String: NotifIdentifiers.notificationKeyAccount,
        ]
    }

    /// Older builds tagged items with an explicit access group; best-effort delete so migration is clean.
    private static func deleteLegacyExplicitGroupItem() {
        var query = baseQuery()
        query[kSecAttrAccessGroup as String] = NotifIdentifiers.keychainAccessGroup
        SecItemDelete(query as CFDictionary)
    }

    public static func loadOrCreatePublicKey() throws -> P256.KeyAgreement.PublicKey {
        try loadOrCreate().publicKey
    }

    public static func privateKeyIfPresent() -> P256.KeyAgreement.PrivateKey? {
        try? read()
    }

    public static func loadOrCreate() throws -> P256.KeyAgreement.PrivateKey {
        deleteLegacyExplicitGroupItem()
        if let existing = try readOrRecover() {
            try ensureAccessibleAfterFirstUnlock(existing)
            return existing
        }
        let key = P256.KeyAgreement.PrivateKey()
        try persist(key)
        return key
    }

    /// Re-persist an existing key with after-first-unlock accessibility (older builds may have used WhenUnlocked).
    public static func ensureAccessibleAfterFirstUnlock() {
        deleteLegacyExplicitGroupItem()
        guard let key = try? readOrRecover() else { return }
        try? ensureAccessibleAfterFirstUnlock(key)
    }

    private static func ensureAccessibleAfterFirstUnlock(_ key: P256.KeyAgreement.PrivateKey) throws {
        var query = baseQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = false
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let attrs = item as? [String: Any],
              let accessible = attrs[kSecAttrAccessible as String] as? String else {
            return
        }
        if accessible == afterFirstUnlock { return }
        try persist(key)
    }

    private static func persist(_ key: P256.KeyAgreement.PrivateKey) throws {
        SecItemDelete(baseQuery() as CFDictionary)
        deleteLegacyExplicitGroupItem()
        var attrs = baseQuery()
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

    /// On unreadable legacy items (wrong accessibility / orphan explicit-group row), delete and mint fresh.
    private static func readOrRecover() throws -> P256.KeyAgreement.PrivateKey? {
        do {
            return try read()
        } catch let KeyError.keychainRead(status) {
            switch status {
            case errSecInteractionNotAllowed, errSecNoAccessForItem:
                SecItemDelete(baseQuery() as CFDictionary)
                deleteLegacyExplicitGroupItem()
                return nil
            default:
                throw KeyError.keychainRead(status)
            }
        }
    }

    public static func deleteForTesting() {
        SecItemDelete(baseQuery() as CFDictionary)
        deleteLegacyExplicitGroupItem()
    }
}

extension NotificationKey.KeyError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .keychainStore(let status):
            return "notification key keychain store failed OSStatus=\(status)"
        case .keychainRead(let status):
            return "notification key keychain read failed OSStatus=\(status)"
        case .malformedRepresentation:
            return "notification key malformed keychain payload"
        }
    }
}
