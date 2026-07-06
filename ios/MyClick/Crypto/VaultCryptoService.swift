import Foundation
import CryptoKit

/// The owner-path content-key wrapping service (PROTOCOL.md §4.1 step 7, §6.3;
/// data-model.md §4.1).
///
/// Implements the **vault side** of the wrap chain — the only side in scope for Slice 3:
///
///   1. A fresh per-person **content key** (AES-256) encrypts that person's templates
///      (the embeddings). The embedding ciphertext is stored exactly once (§6.3).
///   2. That content key is wrapped under the account **vault key**, giving the owner
///      private access at rest (§3.1).
///
/// The decrypt path is the mirror: unwrap the content key with the vault key, then decrypt
/// the embedding.
///
/// **Not improvised.** Both steps use `BlobCrypto` — the AES-256-GCM seal/open and the
/// symmetric key-wrap already shipped on-device for the pocket store and sidecars
/// (§4.8/§8.8 name AES-256-GCM under a per-file content key wrapped by an outer key; this
/// applies the identical discipline to embeddings, exactly as §6.3 says: "each person has
/// a single content-key that encrypts their template set ... the same content-key is also
/// wrapped under the owner's vault key"). No new primitive is introduced.
///
/// > **PROTOCOL.md gap noted:** §3/§5/§6 fix that the vault key wraps content keys and
/// > content keys encrypt embeddings (AES-256 per §3.1), but they do **not** explicitly
/// > name the AEAD *mode* for the biometric hierarchy (GCM is named only for the device
/// > store and sidecars, §4.8/§8.8). Reusing AES-256-GCM here is the consistent,
/// > non-improvised choice — it matches the one AEAD the rest of the app already uses —
/// > but the mode is an inference, not a spec literal. Flagged for the report.
///
/// ### Slice-4 seam (group-key path — NOT built here)
/// A person's content key must *also* be wrapped under each Click group key they are opted
/// into (§6.3). That wrap is produced with the same `BlobCrypto.wrap(_:under:)` against the
/// group key instead of the vault key — see `wrapContentKey(_:under:)` below, which takes
/// an arbitrary outer `SymmetricKey` and is the join point Slice 4 calls with a group key.
struct VaultCryptoService {
    let vaultKey: VaultKey

    /// One sealed person template plus the content-key wrap needed to open it (vault side).
    struct SealedEmbedding {
        var embeddingCiphertext: Data   // AES-256-GCM under the per-person content key
        var wrappedContentKey: Data     // the content key, wrapped under the vault key
    }

    /// A whole person's template set sealed under a SINGLE content key (§6.3): N template
    /// ciphertexts (one per slot, in order) plus the one vault wrap that opens them all.
    struct SealedTemplateSet {
        var templateCiphertexts: [Data]
        var wrappedContentKey: Data
    }

    init(vaultKey: VaultKey) { self.vaultKey = vaultKey }

    // MARK: - Content keys

    /// Mint a fresh per-person content key (AES-256, §6.3 "one per person"). Non-throwing:
    /// `SymmetricKey(size:)` cannot fail (it reads secure random bytes into a fixed-size buffer),
    /// so this never throws — the signature stays honest so call sites don't carry a dead `try` (#523).
    func newPersonContentKey() -> SymmetricKey { SymmetricKey(size: .bits256) }

    /// Wrap a content key under the vault key (owner-private access, §3.1/§6.3).
    func wrapContentKeyUnderVault(_ contentKey: SymmetricKey) throws -> Data {
        try BlobCrypto.wrap(contentKey, under: vaultKey.symmetricKey)
    }

    func unwrapContentKeyFromVault(_ wrapped: Data) throws -> SymmetricKey {
        try BlobCrypto.unwrap(wrapped, under: vaultKey.symmetricKey)
    }

    /// Slice-4 seam: wrap a content key under an arbitrary outer key (a Click group key).
    /// The group-key *derivation/distribution* is Slice 4; this is only the wrap join point,
    /// proving the content-key indirection is audience-agnostic (§6.3).
    func wrapContentKey(_ contentKey: SymmetricKey, under outerKey: SymmetricKey) throws -> Data {
        try BlobCrypto.wrap(contentKey, under: outerKey)
    }

    // MARK: - Embeddings (templates)

    /// Encrypt one template under the person's content key.
    func encryptTemplate(_ plaintext: Data, with contentKey: SymmetricKey) throws -> Data {
        try BlobCrypto.seal(plaintext, with: contentKey)
    }

    func decryptTemplate(_ ciphertext: Data, with contentKey: SymmetricKey) throws -> Data {
        try BlobCrypto.open(ciphertext, with: contentKey)
    }

    // MARK: - One-shot convenience (mint content key, encrypt, wrap)

    /// Encrypt an embedding under a fresh content key and wrap that key under the vault key
    /// — the full owner-side seal for one template, in one call.
    func encryptEmbedding(_ embedding: Data) throws -> SealedEmbedding {
        let contentKey = newPersonContentKey()
        let ciphertext = try encryptTemplate(embedding, with: contentKey)
        let wrapped = try wrapContentKeyUnderVault(contentKey)
        return SealedEmbedding(embeddingCiphertext: ciphertext, wrappedContentKey: wrapped)
    }

    /// Unwrap the content key with the vault key and decrypt the embedding (owner read).
    func decryptEmbedding(ciphertext: Data, wrappedContentKey: Data) throws -> Data {
        let contentKey = try unwrapContentKeyFromVault(wrappedContentKey)
        return try decryptTemplate(ciphertext, with: contentKey)
    }

    /// Seal a whole person's template set under ONE fresh content key, wrapped once under
    /// the vault key — the correct shape for enrolling a 6-template person (§4.3, §6.3).
    func sealTemplateSet(_ templates: [Data]) throws -> SealedTemplateSet {
        let contentKey = newPersonContentKey()
        let ciphertexts = try templates.map { try encryptTemplate($0, with: contentKey) }
        let wrapped = try wrapContentKeyUnderVault(contentKey)
        return SealedTemplateSet(templateCiphertexts: ciphertexts, wrappedContentKey: wrapped)
    }

    /// Re-seal a person's template set under an ALREADY-KNOWN content key — never minting a
    /// fresh one (§6.3 "one embedding, many locks"). This is the re-enrolment shape: when a
    /// person's looks change after the first enrolment, the new templates are sealed under the
    /// SAME content key the server already holds wrapped (the vault wrap + every Click group
    /// wrap), so those existing wraps keep opening the new ciphertexts unchanged — only the
    /// embedding ciphertexts are replaced. Returns just the ciphertexts (no wrap to re-write,
    /// because the content key is unchanged).
    func resealTemplateSet(_ templates: [Data], under contentKey: SymmetricKey) throws -> [Data] {
        try templates.map { try encryptTemplate($0, with: contentKey) }
    }

    // MARK: - App-domain PII fields under the content key (E2EE at rest — names first)

    /// Seal one app-domain PII field (a person's display name) under the person's content key
    /// (AES-256-GCM). This is the SAME content key and the SAME AEAD the templates use — the
    /// name "is just another thing the content key locks" (spec §3): exactly the audience that
    /// can already recognise the person can read their name, and the server, holding only
    /// ciphertext and the existing wraps, reads neither the face nor the name. No new key
    /// material is introduced; `sealField` is literally `BlobCrypto.seal` under the content key.
    ///
    /// > Closes the PROTOCOL.md §4.8/§8.8 gap the type doc flags above: the content-key field
    /// > seals are AES-256-GCM, the one AEAD the rest of the app already uses.
    func sealField(_ plaintext: Data, with contentKey: SymmetricKey) throws -> Data {
        try BlobCrypto.seal(plaintext, with: contentKey)
    }

    /// Open one app-domain PII field sealed under the person's content key (the mirror of
    /// `sealField`). AES-GCM is authenticated, so a wrong content key or a tampered/truncated
    /// ciphertext THROWS rather than yielding attacker-chosen text — which the decrypt-on-read
    /// path turns into fail-closed (the name is simply not shown), never a plaintext fallback.
    func openField(_ ciphertext: Data, with contentKey: SymmetricKey) throws -> Data {
        try BlobCrypto.open(ciphertext, with: contentKey)
    }

    // MARK: - App-domain PII fields under the VAULT key directly (the account's OWN datum)

    /// Seal one app-domain PII field directly under the VAULT key (AES-256-GCM) — for a datum whose
    /// only audience is the account itself, across its own devices (the account's own display name,
    /// migration 0027 / design §3.1). The vault key is per-account and escrowed in iCloud Keychain
    /// (PROTOCOL.md §3.1/§10), so the value decrypts on every device the account signs into, and no
    /// other account — nor the server — can read it. There is NO content-key indirection here: a
    /// self-only datum has exactly one audience (self), and the vault key IS self's private key, so
    /// the field is sealed under it directly. No new key material; this is `BlobCrypto.seal` under
    /// the vault key.
    func sealUnderVault(_ plaintext: Data) throws -> Data {
        try BlobCrypto.seal(plaintext, with: vaultKey.symmetricKey)
    }

    /// Open one app-domain PII field sealed directly under the vault key (the mirror of
    /// `sealUnderVault`). AES-GCM is authenticated, so a wrong vault key or a tampered/truncated
    /// ciphertext THROWS rather than yielding attacker-chosen text — which the decrypt-on-read path
    /// turns into fail-closed (the self-name is simply not shown), never a plaintext fallback.
    func openUnderVault(_ ciphertext: Data) throws -> Data {
        try BlobCrypto.open(ciphertext, with: vaultKey.symmetricKey)
    }
}
