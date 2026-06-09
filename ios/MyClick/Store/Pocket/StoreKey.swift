import Foundation
import CryptoKit
import Security

/// Supplies the device store key that wraps every per-item content key.
protocol StoreKeyProviding {
    func storeKey() throws -> SymmetricKey
}

/// Production: a 256-bit key held in the Keychain, device-bound and never escrowed.
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` + non-synchronizable => not in iCloud
/// Keychain, not in backups, and unavailable while the device is locked.
struct KeychainStoreKeyProvider: StoreKeyProviding {
    let service: String
    let account: String

    init(service: String = "com.myclick.pocket", account: String = "device-store-key") {
        self.service = service
        self.account = account
    }

    func storeKey() throws -> SymmetricKey {
        if let existing = try load() { return existing }
        let key = SymmetricKey(size: .bits256)
        try add(key)
        return key
    }

    private func baseQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private func load() throws -> SymmetricKey? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw StoreError.keychain(status)
        }
        return SymmetricKey(data: data)
    }

    private func add(_ key: SymmetricKey) throws {
        var attrs = baseQuery()
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attrs[kSecAttrSynchronizable as String] = false
        attrs[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }

    /// Test-only cleanup so simulator keychain state does not leak between runs.
    func deleteForTesting() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw StoreError.keychain(status)
        }
    }
}

/// Tests: a fixed in-memory key, no Keychain. Lets the crypto/persistence logic
/// be exercised purely, in the spirit of the existing protocol+fake test style.
final class InMemoryStoreKeyProvider: StoreKeyProviding {
    private let key: SymmetricKey
    init(key: SymmetricKey = SymmetricKey(size: .bits256)) { self.key = key }
    func storeKey() throws -> SymmetricKey { key }
}
