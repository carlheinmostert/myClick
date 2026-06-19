import Foundation
import CryptoKit
import Security

/// Generates and persists the account identity key (PROTOCOL.md §3.1, §10.2).
///
/// The identity key is **device-bound and never escrowed** (§10.2: "The Secure Enclave
/// identity key is device-specific and non-exportable — it never leaves the chip, so it
/// is never the thing that gets recovered. On a new device, the app generates a fresh
/// identity key"). So its persisted representation lives in the Keychain device-only and
/// non-synchronisable — the same accessibility class `RosterCryptoKey` and the device
/// store key use (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never synced to iCloud
/// Keychain, never in a backup).
///
/// What is persisted is the key's `dataRepresentation`:
///   * On the Secure Enclave path this is the Enclave's **opaque, device-bound** blob —
///     not the private scalar. It is only usable on the chip that created it; it cannot
///     reconstruct a usable key on any other device. Persisting it is safe by Apple's
///     design and is exactly how `RosterCryptoKey` persists its SE wrapping key.
///   * On the software (simulator/no-SE) path this is the raw P-256 private key. It is a
///     development-only fallback, never reached on hardware with an Enclave.
struct IdentityKeyStore {
    enum IdentityKeyError: Error, Equatable {
        case keychainStore(OSStatus)
        case keychainRead(OSStatus)
        case malformedRepresentation
    }

    private let account: String
    private let service = "camera.myclick.identity-key"

    /// Forces the software key path even where a Secure Enclave is present. Production
    /// uses `false`; the SE path is selected automatically when available. Mirrors
    /// `RosterCryptoKey.forceBareKey` so the SE-vs-software choice is testable.
    private let forceSoftwareKey: Bool

    init(account: String = "identity-key.v1", forceSoftwareKey: Bool = false) {
        self.account = account
        self.forceSoftwareKey = forceSoftwareKey
    }

    private var useSecureEnclave: Bool {
        !forceSoftwareKey && SecureEnclave.isAvailable
    }

    /// Guard the software fallback so it can only ever run where it is legitimate: the
    /// iOS Simulator (no Enclave hardware) or a test that explicitly forced it
    /// (`forceSoftwareKey`). If the software path is about to be taken on a **real
    /// device**, that is a defect — a device must mint its identity key in the Secure
    /// Enclave (PROTOCOL.md §3.1, §10.2) — so we fail loud rather than silently writing a
    /// non-Enclave key to a phone (CLAUDE.md "no silent fallbacks"). `SecureEnclave.
    /// isAvailable` is already false on the simulator, so this branch is normally only
    /// reached there; the assertion is belt-and-braces for the impossible case.
    private func assertSoftwarePathIsLegitimate() {
        precondition(
            DeviceEnvironment.isSimulator || forceSoftwareKey,
            "IdentityKeyStore selected the software-key fallback on a real device. The "
                + "identity key MUST be minted in the Secure Enclave on hardware "
                + "(PROTOCOL.md §3.1). This is a defect, not a runtime condition to absorb."
        )
    }

    /// Returns the identity key, generating and persisting it on first use. Stable across
    /// calls (the published public key never changes once minted).
    func loadOrCreate() throws -> IdentityKey {
        if let existing = try read() { return existing }
        let key = try generate()
        try persist(key)
        return key
    }

    // MARK: - Generation

    private func generate() throws -> IdentityKey {
        if useSecureEnclave {
            return IdentityKey(backing: .secureEnclave(try SecureEnclave.P256.KeyAgreement.PrivateKey()))
        } else {
            assertSoftwarePathIsLegitimate()
            return IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        }
    }

    private func representation(of key: IdentityKey) -> Data {
        switch key.backing {
        // SE: opaque, device-bound Enclave blob (not the private scalar).
        case .secureEnclave(let k): return k.dataRepresentation
        // Software fallback: the raw P-256 private key (development-only, never on hardware).
        case .software(let k): return k.rawRepresentation
        }
    }

    private func reconstruct(from data: Data) throws -> IdentityKey {
        if useSecureEnclave {
            let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data)
            return IdentityKey(backing: .secureEnclave(k))
        } else {
            assertSoftwarePathIsLegitimate()
            let k = try P256.KeyAgreement.PrivateKey(rawRepresentation: data)
            return IdentityKey(backing: .software(k))
        }
    }

    // MARK: - Keychain (device-only, never escrowed — §10.2)

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func persist(_ key: IdentityKey) throws {
        // Idempotent write: delete any prior item, then add. No exception-driven control flow.
        SecItemDelete(baseQuery() as CFDictionary)
        var attrs = baseQuery()
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attrs[kSecAttrSynchronizable as String] = false   // device-bound; never to iCloud Keychain
        attrs[kSecValueData as String] = representation(of: key)
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else { throw IdentityKeyError.keychainStore(status) }
    }

    private func read() throws -> IdentityKey? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw IdentityKeyError.malformedRepresentation }
            return try reconstruct(from: data)
        case errSecItemNotFound:
            return nil
        default:
            throw IdentityKeyError.keychainRead(status)
        }
    }

    /// Best-effort removal of the stored key. Used by tests for isolation.
    func deleteForTesting() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}
