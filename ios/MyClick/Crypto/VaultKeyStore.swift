import Foundation
import CryptoKit
import Security

/// Escrows and recovers the account vault key via iCloud Keychain (PROTOCOL.md §3.2, §10).
///
/// Recovery is by iCloud Keychain escrow, **not** a user-held recovery phrase (§3.2). The
/// vault key is stored as a generic-password Keychain item marked
/// `kSecAttrSynchronizable = true` — that attribute is precisely what places the item in
/// the **iCloud Keychain**, so it syncs to the user's other devices and is re-established
/// on a new device through "Apple ID + device passcode, the standard iCloud Keychain
/// recovery flow" (§10.2). Our server is never in this path (§10.2, §5.2): escrow is
/// between the user and Apple, and Apple is an already-conceded trust anchor (§1.2).
///
/// Accessibility is `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`'s synchronisable
/// counterpart — `kSecAttrAccessibleAfterFirstUnlock` — because a synchronisable item must
/// not be `...ThisDeviceOnly` (that would defeat the escrow). The item is still only
/// readable after the first unlock following a boot.
///
/// > **Not improvised.** §3.1/§10 fix the *what* (AES-256 vault key, iCloud Keychain
/// > escrow, recoverable). The Keychain attribute set below is the standard,
/// > documented way to put a secret into the iCloud Keychain; it adds no cryptographic
/// > construct. The cross-device E2E protection of the escrowed bytes is provided by
/// > iCloud Keychain itself (Apple), exactly as §3.2 intends.
struct VaultKeyStore {
    enum VaultKeyError: Error, Equatable {
        case keychainStore(OSStatus)
        case keychainRead(OSStatus)
        case malformed
    }

    private let account: String
    private let service = "camera.myclick.vault-key"

    init(account: String = "vault-key.v1") {
        self.account = account
    }

    /// Returns the vault key, minting and escrowing it on first use. Stable across calls
    /// and recovered by a fresh store instance for the same account (the new-device shape).
    func loadOrCreate() throws -> VaultKey {
        if let existing = try read() { return existing }
        let key = VaultKey.generate()
        try escrow(key)
        return key
    }

    // MARK: - iCloud Keychain escrow (§10)

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            // Synchronizable is part of the item's identity for matching: the same flag
            // must be present on read and delete as on add, or the item is not found.
            kSecAttrSynchronizable as String: true,
        ]
    }

    private func escrow(_ key: VaultKey) throws {
        // Idempotent write: delete any prior escrow item, then add. No exception-driven flow.
        SecItemDelete(baseQuery() as CFDictionary)
        var attrs = baseQuery()
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        attrs[kSecValueData as String] = key.symmetricKey.rawBytes
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultKeyError.keychainStore(status) }
    }

    private func read() throws -> VaultKey? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw VaultKeyError.malformed }
            return VaultKey(SymmetricKey(data: data))
        case errSecItemNotFound:
            return nil
        default:
            throw VaultKeyError.keychainRead(status)
        }
    }

    // MARK: - Test support

    /// True if the escrowed item carries `kSecAttrSynchronizable` (the iCloud-Keychain
    /// routing attribute). Used by tests to assert the escrow posture.
    func storedItemIsSynchronizable() throws -> Bool {
        var query = baseQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let attrs = item as? [String: Any] else {
            throw VaultKeyError.keychainRead(status)
        }
        return (attrs[kSecAttrSynchronizable as String] as? Bool) == true
    }

    /// Best-effort removal of the escrowed key. Used by tests for isolation.
    func deleteForTesting() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}
