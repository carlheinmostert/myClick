import Foundation
import CryptoKit
import Security

/// Owns the symmetric key that seals the on-disk roster.
///
/// The raw 256-bit roster key never persists in the clear. Its bytes live in the
/// Keychain as a generic-password item with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`,
/// so the roster can only be decrypted while the device is unlocked and the key never
/// rides out in an iCloud/iTunes backup.
///
/// Where the Secure Enclave is available (`SecureEnclave.isAvailable` — real A14+
/// hardware, NOT the iOS simulator), the roster key is wrapped under a non-extractable
/// Secure Enclave P256 key before being stored, so the bare key is never at rest. Where
/// it is absent (simulator, older hardware) we fall back — loudly, via an explicit
/// branch — to storing the bare key behind the same device-only accessibility.
///
/// See `docs/protocol/roster-encryption.md` for the full scheme. The SE-wrapping path is
/// device-only and is NOT exercised by simulator tests.
struct RosterCryptoKey {
    enum CryptoKeyError: Error {
        case keychainStore(OSStatus)
        case keychainDelete(OSStatus)
        case keychainRead(OSStatus)
        case secureEnclaveWrapFailed
    }

    /// Keychain account under which the (possibly wrapped) roster key is stored.
    /// Injectable so tests can isolate to a unique account and clean up afterwards.
    private let account: String
    private let service = "camera.myclick.roster-key"

    /// Forces the keychain-bare-key path even on hardware that has a Secure Enclave.
    /// Production uses `false`; the SE path is selected automatically when available.
    private let forceBareKey: Bool

    init(account: String = "roster-key.v1", forceBareKey: Bool = false) {
        self.account = account
        self.forceBareKey = forceBareKey
    }

    /// Returns the roster key, generating and persisting it on first use.
    func loadOrCreate() throws -> SymmetricKey {
        #if targetEnvironment(simulator)
        // Simulator outside XCTest (the real app + DEBUG rigs) has no Keychain entitlement, so the
        // Keychain path below would throw -34018 and the eager store init would fatalError on launch.
        // Use a deterministic in-process key instead. Compiled out of device/release builds, and
        // false under XCTest so the CI store-crypto tests still exercise the real Keychain (#272).
        if SimulatorDevStoreKeys.isActive {
            return SimulatorDevStoreKeys.roster
        }
        #endif
        if let existing = try readStoredKey() {
            return existing
        }
        let key = SymmetricKey(size: .bits256)
        try store(key)
        return key
    }

    // MARK: - Storage

    private var useSecureEnclave: Bool {
        !forceBareKey && SecureEnclave.isAvailable
    }

    private func store(_ key: SymmetricKey) throws {
        let payload: Data
        if useSecureEnclave {
            // Device-only path: wrap the roster key under a non-extractable SE key.
            payload = try wrapWithSecureEnclave(key)
        } else {
            // Simulator / no-SE path: store the bare key bytes, device-only accessibility.
            payload = keyData(key)
        }
        try writeKeychain(payload)
    }

    private func readStoredKey() throws -> SymmetricKey? {
        guard let payload = try readKeychain() else { return nil }
        if useSecureEnclave {
            return try unwrapWithSecureEnclave(payload)
        } else {
            return SymmetricKey(data: payload)
        }
    }

    // MARK: - Keychain

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrAccount as String: account,
        ]
    }

    private func writeKeychain(_ data: Data) throws {
        // Idempotent write: delete any prior item, then add. No exception-driven control flow.
        // FAIL LOUD on a delete that neither succeeded nor no-op'd (issue #443): swallowing the status let
        // a failed delete (e.g. the Keychain locked before first unlock, an ACL conflict) leave a stale
        // item behind. A stale item plus a fresh add yields TWO items matching the same query, which can
        // make a later `SecItemCopyMatching` fail — a roster key we can no longer read. `errSecItemNotFound`
        // is the expected first-write case (nothing to delete) and is not an error.
        let deleteStatus = SecItemDelete(baseQuery() as CFDictionary)
        guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
            throw CryptoKeyError.keychainDelete(deleteStatus)
        }
        var add = baseQuery()
        add[kSecValueData as String] = data
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw CryptoKeyError.keychainStore(status) }
    }

    private func readKeychain() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            return item as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw CryptoKeyError.keychainRead(status)
        }
    }

    /// Best-effort removal of the stored key. Used by tests for isolation.
    func deleteStoredKey() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    // MARK: - Secure Enclave wrapping (device-only; unverified on simulator)

    private func wrapWithSecureEnclave(_ key: SymmetricKey) throws -> Data {
        let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey()
        let wrappingKey = try deriveWrappingKey(from: enclaveKey)
        let sealed = try AES.GCM.seal(keyData(key), using: wrappingKey)
        guard let combined = sealed.combined else { throw CryptoKeyError.secureEnclaveWrapFailed }
        // Persist [enclaveKeyRepresentation length][enclaveKeyRepresentation][wrapped roster key].
        let rep = enclaveKey.dataRepresentation
        var out = Data()
        var repLen = UInt32(rep.count).littleEndian
        withUnsafeBytes(of: &repLen) { out.append(contentsOf: $0) }
        out.append(rep)
        out.append(combined)
        return out
    }

    private func unwrapWithSecureEnclave(_ payload: Data) throws -> SymmetricKey {
        guard payload.count > 4 else { throw CryptoKeyError.secureEnclaveWrapFailed }
        let repLen = payload.prefix(4).withUnsafeBytes { Int($0.load(as: UInt32.self).littleEndian) }
        let repStart = 4
        let repEnd = repStart + repLen
        guard payload.count > repEnd else { throw CryptoKeyError.secureEnclaveWrapFailed }
        let rep = payload.subdata(in: repStart..<repEnd)
        let wrapped = payload.subdata(in: repEnd..<payload.count)
        let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: rep)
        let wrappingKey = try deriveWrappingKey(from: enclaveKey)
        let box = try AES.GCM.SealedBox(combined: wrapped)
        let raw = try AES.GCM.open(box, using: wrappingKey)
        return SymmetricKey(data: raw)
    }

    private func deriveWrappingKey(from enclaveKey: SecureEnclave.P256.KeyAgreement.PrivateKey) throws -> SymmetricKey {
        // Self-ECDH key-wrap. CryptoKit's Secure Enclave API exposes only
        // KeyAgreement and Signing — there is NO direct "encrypt with the SE
        // key" primitive. So we derive a deterministic AES-GCM wrapping key by
        // having the Enclave key do ECDH key-agreement with its OWN public key,
        // then HKDF the result. This looks unusual (DH normally has two
        // parties) but is the accepted workaround, and is sound here: the SE
        // private scalar is non-extractable — it never leaves the chip — so the
        // wrapping key can only ever be reproduced by THIS device's Enclave.
        // Full rationale + alternatives considered: ADR-0013 and PROTOCOL.md
        // (roster key-wrapping / Secure-Enclave self-ECDH). Decision (#311):
        // keep this scheme; the gap was documentation, not the crypto.
        let shared = try enclaveKey.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey)
        return shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("camera.myclick.roster-key-wrap".utf8),
            sharedInfo: Data(),
            outputByteCount: 32)
    }

    private func keyData(_ key: SymmetricKey) -> Data {
        key.withUnsafeBytes { Data($0) }
    }
}
