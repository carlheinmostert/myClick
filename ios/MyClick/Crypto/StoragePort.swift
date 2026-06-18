import Foundation

/// The Storage Port (data-model.md §2; PROTOCOL.md §5).
///
/// The protocol core depends only on this abstract interface. It "traffics *only* in
/// opaque ciphertext and identifiers. It never carries plaintext, and it never carries an
/// app-domain concept — it knows nothing of licences, premises, pricing, or roster
/// approval" (data-model §2). The concrete adapter (`ApiClientStoragePort`) implements it
/// by calling the family-6 RPCs — the only family the adapter calls.
///
/// Slice 3 defines the **owner / vault-key** operations. The group-key operations
/// (distribute / rotate / fetch-my-group-key-wraps) are Slice 4; their seams are declared
/// here as documented TODOs so the port's shape is visible, but they are intentionally not
/// implemented in this slice.
protocol StoragePort {

    /// Store one owned (vault-side) template: the embedding ciphertext for the slot, plus
    /// the content key wrapped under the owner's vault key. Both are opaque bytes.
    ///
    /// Maps to `store_embedding` (the ciphertext) + `put_content_key_wraps` (one vault
    /// wrap). The server stores ciphertext and the wrap and can decrypt neither (§5.2).
    func storeOwnedTemplate(
        personID: UUID,
        templateIndex: Int,
        embeddingCiphertext: Data,
        wrappedContentKey: Data,
        modelVersion: String
    ) async throws

    /// Store a whole person's template set (§4.3, §6.3): one embedding ciphertext per slot
    /// (`templateCiphertexts[i]` → slot `i`), plus the single content-key wrap that opens
    /// them all, wrapped under the owner's vault key. All opaque bytes.
    func storeOwnedTemplateSet(
        personID: UUID,
        templateCiphertexts: [Data],
        wrappedContentKey: Data,
        modelVersion: String
    ) async throws

    /// Fetch an account's identity public key — the wrap target (public by construction,
    /// §5.1). Opaque bytes; `nil` if the account has not published a key yet.
    func fetchAccountPublicKey(accountID: UUID) async throws -> Data?
}

/// The concrete Storage Port: implements the abstract port by calling the family-6 RPCs
/// through the typed `KeyDistributionApi` (which `ApiClient` conforms to).
///
/// It is a pure translation layer: opaque `Data` ⇄ base64 string ⇄ RPC. It performs no
/// cryptography and holds no key — all sealing happens in `VaultCryptoService` before the
/// bytes reach the port, which is exactly why the port can be "opaque ciphertext only".
struct ApiClientStoragePort: StoragePort {
    private let api: KeyDistributionApi

    init(api: KeyDistributionApi) { self.api = api }

    func storeOwnedTemplate(
        personID: UUID,
        templateIndex: Int,
        embeddingCiphertext: Data,
        wrappedContentKey: Data,
        modelVersion: String
    ) async throws {
        // 1. The embedding ciphertext for this slot (opaque base64).
        try await api.storeEmbedding(
            personID: personID,
            templateIndex: templateIndex,
            ciphertextBase64: embeddingCiphertext.base64EncodedString(),
            modelVersion: modelVersion)

        // 2. The content key wrapped under the owner's vault key (owner-private access).
        //    Exactly one vault wrap; the group wraps are Slice 4.
        try await api.putContentKeyWraps(
            personID: personID,
            wraps: [.vault(wrappedContentKeyBase64: wrappedContentKey.base64EncodedString())])
    }

    func storeOwnedTemplateSet(
        personID: UUID,
        templateCiphertexts: [Data],
        wrappedContentKey: Data,
        modelVersion: String
    ) async throws {
        // One store_embedding per slot (opaque base64).
        for (index, ciphertext) in templateCiphertexts.enumerated() {
            try await api.storeEmbedding(
                personID: personID,
                templateIndex: index,
                ciphertextBase64: ciphertext.base64EncodedString(),
                modelVersion: modelVersion)
        }
        // A single vault wrap of the person's one content key (§6.3).
        try await api.putContentKeyWraps(
            personID: personID,
            wraps: [.vault(wrappedContentKeyBase64: wrappedContentKey.base64EncodedString())])
    }

    func fetchAccountPublicKey(accountID: UUID) async throws -> Data? {
        guard let base64 = try await api.fetchAccountPubkey(accountID: accountID) else { return nil }
        return Data(base64Encoded: base64)
    }

    // MARK: - Slice-4 seams (group-key path — NOT implemented in Slice 3)
    //
    // These are the join points where the per-Click GROUP-KEY ratchet attaches. They are
    // intentionally absent from the `StoragePort` protocol surface above (so Slice 3 ships
    // only the owner path) and are listed here as the explicit hand-off:
    //
    //   * storeGroupContentKeyWrap(personID:groupKeyVersionID:wrappedContentKey:)
    //       → api.putContentKeyWraps(personID:, wraps: [.group(versionID:, ...)])
    //       Adds the group-key wrap of a person's content key (§6.3), alongside the vault
    //       wrap this slice already writes.
    //   * distributeGroupKey(clickID:version:memberWraps:)
    //       → api.distributeGroupKey(...)            (admit; §6.2)
    //   * rotateGroupKey(clickID:expectedVersion:newVersion:memberWraps:rewrappedContentKeys:)
    //       → api.rotateGroupKey(...)                (membership change; §6.4/§6.5)
    //   * fetchMyGroupKeyWraps(clickID:) / fetchRosterCiphertext(clickID:)
    //       → api.fetchMyGroupKeyWraps(...) / api.fetchRosterCiphertext(...)   (§7.3)
    //
    // The underlying `KeyDistributionApi` already exposes all of these, so Slice 4 extends
    // the `StoragePort` protocol and adds the (still opaque) translations here — no change
    // to the owner path, no change to the RPC layer.
}
