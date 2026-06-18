import Foundation
import CryptoKit

/// The owner-path crypto composition root (PROTOCOL.md §3, §4, §10).
///
/// `CryptoCore` is the single seam the app's enrolment flow calls. It owns the three things
/// the owner path needs and wires them together:
///   * the **identity key** (Secure Enclave P-256, §3.1) — minted/loaded and its public key
///     published as the wrap target;
///   * the **vault key** (AES-256, escrowed to iCloud Keychain, §3.2/§10) — minted/loaded
///     and recoverable;
///   * the **Storage Port** (data-model §2) — over which only opaque ciphertext + ids flow.
///
/// It deliberately covers **only the owner / vault-key path** (Slice 3). The per-Click
/// group-key ratchet — distributing/rotating a group key and wrapping a content key under
/// it for multi-member sharing — is **Slice 4**; the seams are marked below and in
/// `StoragePort` / `VaultCryptoService`.
final class CryptoCore {
    private let identityKeyStore: IdentityKeyStore
    private let vaultKeyStore: VaultKeyStore
    private let storagePort: StoragePort

    private var identityKey: IdentityKey?
    private var vaultKey: VaultKey?

    init(identityKeyStore: IdentityKeyStore = IdentityKeyStore(),
         vaultKeyStore: VaultKeyStore = VaultKeyStore(),
         storagePort: StoragePort) {
        self.identityKeyStore = identityKeyStore
        self.vaultKeyStore = vaultKeyStore
        self.storagePort = storagePort
    }

    /// Establish (or load) the account's identity key and vault key, returning the identity
    /// **public key** to publish via `publish_identity_key`. Idempotent: subsequent calls
    /// return the same already-established key. On a new device this mints a fresh identity
    /// key (§10.2) and recovers the escrowed vault key from iCloud Keychain.
    @discardableResult
    func bootstrap() throws -> Data {
        let identity = try identityKeyStore.loadOrCreate()
        self.identityKey = identity
        self.vaultKey = try vaultKeyStore.loadOrCreate()
        return identity.publicKeyData
    }

    /// The vault-side content-key service, bound to the established vault key.
    func vaultCrypto() throws -> VaultCryptoService {
        guard let vaultKey else { throw CryptoCoreError.notBootstrapped }
        return VaultCryptoService(vaultKey: vaultKey)
    }

    /// Enrol an owned person: seal their whole template set under ONE fresh content key
    /// (§4.3, §6.3), wrap that content key under the vault key, and push the opaque
    /// ciphertexts + the single wrap across the Storage Port (§4.1 steps 7–8). The
    /// plaintext templates are never written and never cross the port.
    ///
    /// The caller is responsible for the §4.6 zeroing of the in-memory plaintext templates
    /// after this returns (the crops/embeddings are the enrolment session's, not the
    /// crypto core's, to hold).
    func enrolOwnedPerson(
        personID: UUID, templates: [Data], modelVersion: String
    ) async throws {
        let sealed = try vaultCrypto().sealTemplateSet(templates)
        try await storagePort.storeOwnedTemplateSet(
            personID: personID,
            templateCiphertexts: sealed.templateCiphertexts,
            wrappedContentKey: sealed.wrappedContentKey,
            modelVersion: modelVersion)
        // NOTE (Slice 4): when the person is opted into a Click, ALSO wrap this person's
        // content key under that Click's group key and store it as a `.group` wrap (§6.3).
        // The content key is the same; only the outer wrap is added. See `VaultCryptoService
        // .wrapContentKey(_:under:)` and the `StoragePort` Slice-4 seams.
    }

    enum CryptoCoreError: Error, Equatable {
        case notBootstrapped
    }
}
