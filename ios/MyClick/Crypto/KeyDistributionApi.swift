import Foundation

/// The narrow family-6 surface the Storage Port adapter depends on (data-model.md §7.7).
///
/// This protocol is the seam that lets the adapter be unit-tested with a mock instead of a
/// live `SupabaseClient` session. It mirrors exactly the family-6 methods of `ApiClient` —
/// "the only family the protocol adapter calls" (data-model §2). Conforming `ApiClient` to
/// it changes nothing about its behaviour; it only names the subset the port needs, so a
/// test double can stand in (a live end-to-end test needs a magic-link session, which is
/// not wired yet — the protocol-and-fake style mirrors `StoreKeyProviding`).
///
/// Every parameter and return value here is **opaque** — base64 ciphertext and ids — never
/// plaintext, never an app-domain concept (data-model §2; PROTOCOL.md §5).
protocol KeyDistributionApi {
    @discardableResult
    func storeEmbedding(
        personID: UUID, templateIndex: Int, ciphertextBase64: String, modelVersion: String
    ) async throws -> UUID

    @discardableResult
    func putContentKeyWraps(personID: UUID, wraps: [ContentKeyWrap]) async throws -> Int

    @discardableResult
    func distributeGroupKey(clickID: UUID, version: Int, memberWraps: [MemberWrap]) async throws -> UUID

    @discardableResult
    func rotateGroupKey(
        clickID: UUID, expectedVersion: Int, newVersion: Int,
        memberWraps: [MemberWrap], rewrappedContentKeys: [RewrappedContentKey],
        nameReseals: GroupNameReseals, removedAccountID: UUID?
    ) async throws -> UUID

    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapRow]
    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextRow]
    func fetchAccountPubkey(accountID: UUID) async throws -> String?

    /// Fetch the admin device's pre-rotation re-seal inputs (migration 0031, PROTOCOL.md §9.6):
    /// the Click name ciphertext + each active member's account_id, identity public key, and
    /// member-name ciphertext/version, all opaque base64. Admin-gated. The admin re-seals every
    /// group-key-sealed name under the new version before calling `rotateGroupKey`.
    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputRow]

    /// Fetch an OWNED person's `vault_key` content-key wrap, base64, or `nil` when none exists
    /// (migration 0029). The home-Click-independent recovery seam: the vault key always opens this
    /// wrap, so a stale/duplicate home Click can't block a name/age-band re-seal. Guardian-gated.
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> String?
}

/// `ApiClient` already implements every one of these — this just names the conformance so
/// the Storage Port can depend on the protocol, not the concrete client.
extension ApiClient: KeyDistributionApi {}
