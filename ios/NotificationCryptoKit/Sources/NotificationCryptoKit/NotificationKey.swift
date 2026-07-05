import Foundation
import CryptoKit
import Security

/// Device-local notification keypair (ADR-0030). Software P-256 key in a shared keychain access group.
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

    public static func loadOrCreatePublicKey() throws -> P256.KeyAgreement.PublicKey {
        try loadOrCreate().publicKey
    }

    public static func privateKeyIfPresent() -> P256.KeyAgreement.PrivateKey? {
        try? read()
    }

    public static func loadOrCreate() throws -> P256.KeyAgreement.PrivateKey {
        if let existing = try read() {
            try ensureAccessibleAfterFirstUnlock(existing)
            return existing
        }
        let key = P256.KeyAgreement.PrivateKey()
        try persist(key)
        return key
    }

    /// Re-persist an existing key with after-first-unlock accessibility (older builds may have used WhenUnlocked).
    public static func ensureAccessibleAfterFirstUnlock() {
        guard let key = try? read() else { return }
        try? ensureAccessibleAfterFirstUnlock(key)
    }

    private static func ensureAccessibleAfterFirstUnlock(_ key: P256.KeyAgreement.PrivateKey) throws {
        var query = baseQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let attrs = item as? [String: Any],
              let accessible = attrs[kSecAttrAccessible as String] as? String else {
            return
        }
        if accessible == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String { return }
        try persist(key)
    }

    private static func persist(_ key: P256.KeyAgreement.PrivateKey) throws {
        SecItemDelete(baseQuery() as CFDictionary)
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

    public static func deleteForTesting() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}
