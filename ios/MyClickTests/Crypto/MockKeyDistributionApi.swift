import Foundation
@testable import MyClick

/// A test double for the family-6 `KeyDistributionApi` surface (data-model.md §7.7).
///
/// Records exactly what the `ApiClientStoragePort` adapter hands to the RPC layer, so the
/// adapter can be unit-tested without a live `SupabaseClient`/magic-link session (which is
/// not wired yet). Everything captured is opaque base64 + ids — the same shape that would
/// cross the real RPC boundary — which is what lets the tests assert the server-can't-see-
/// plaintext invariant at the port boundary (PROTOCOL.md §5.2).
final class MockKeyDistributionApi: KeyDistributionApi {

    struct StoredEmbedding {
        let personID: UUID
        let templateIndex: Int
        let ciphertextBase64: String
        let modelVersion: String
    }
    struct PutWraps {
        let personID: UUID
        let wraps: [ContentKeyWrap]
    }

    private(set) var storedEmbeddings: [StoredEmbedding] = []
    private(set) var contentKeyWraps: [PutWraps] = []
    private(set) var distributedGroupKeys: [(clickID: UUID, version: Int, memberWraps: [MemberWrap])] = []
    private(set) var rotations: [(clickID: UUID, expected: Int, new: Int)] = []
    /// Full rotation detail (Slice 4 port-translation assertions): the member wraps, the re-wrapped
    /// content keys, the re-sealed names, and the removed account handed to `rotate_group_key`.
    private(set) var rotationCalls: [(clickID: UUID, expected: Int, new: Int,
                                      memberWraps: [MemberWrap],
                                      rewrappedContentKeys: [RewrappedContentKey],
                                      nameReseals: GroupNameReseals,
                                      removedAccountID: UUID?)] = []

    /// Canned pubkeys, keyed by account id (base64).
    var pubkeys: [UUID: String] = [:]
    /// Canned roster / group-key rows for fetch tests.
    var rosterRows: [RosterCiphertextRow] = []
    var groupKeyRows: [GroupKeyWrapRow] = []
    /// Canned pre-rotation re-seal input rows (migration 0031) for `fetchRotationReSealInputs`.
    var rotationReSealInputRows: [RotationReSealInputRow] = []

    /// When set, every `distributeGroupKey` throws this BEFORE recording the call — to exercise
    /// the group-key-distribution fail-loud path (mirrors `MockClickApi.errorToThrow`). Default
    /// `nil` leaves the happy path untouched, so other suites that share this mock are unaffected.
    var distributeGroupKeyError: Error?

    @discardableResult
    func storeEmbedding(
        personID: UUID, templateIndex: Int, ciphertextBase64: String, modelVersion: String
    ) async throws -> UUID {
        storedEmbeddings.append(.init(
            personID: personID, templateIndex: templateIndex,
            ciphertextBase64: ciphertextBase64, modelVersion: modelVersion))
        return UUID()
    }

    @discardableResult
    func putContentKeyWraps(personID: UUID, wraps: [ContentKeyWrap]) async throws -> Int {
        contentKeyWraps.append(.init(personID: personID, wraps: wraps))
        return wraps.count
    }

    @discardableResult
    func distributeGroupKey(clickID: UUID, version: Int, memberWraps: [MemberWrap]) async throws -> UUID {
        if let distributeGroupKeyError { throw distributeGroupKeyError }
        distributedGroupKeys.append((clickID, version, memberWraps))
        return UUID()
    }

    @discardableResult
    func rotateGroupKey(
        clickID: UUID, expectedVersion: Int, newVersion: Int,
        memberWraps: [MemberWrap], rewrappedContentKeys: [RewrappedContentKey],
        nameReseals: GroupNameReseals, removedAccountID: UUID?
    ) async throws -> UUID {
        rotations.append((clickID, expectedVersion, newVersion))
        rotationCalls.append((clickID, expectedVersion, newVersion, memberWraps,
                              rewrappedContentKeys, nameReseals, removedAccountID))
        return UUID()
    }

    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapRow] { groupKeyRows }
    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextRow] { rosterRows }

    /// Group-key vault escrow (migration 0054, ADR-0019 Option B). Record-only: the durability
    /// write is captured so the adapter's port-translation can be asserted; the recovery read is
    /// canned. Default `nil` reader leaves suites that don't exercise escrow untouched.
    private(set) var groupKeyVaultWraps: [(groupKeyVersionID: UUID, wrappedGroupKeyBase64: String)] = []
    var groupKeyVaultWrapRows: [GroupKeyVaultWrapRow] = []
    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: String) async throws {
        groupKeyVaultWraps.append((groupKeyVersionID, wrappedGroupKey))
    }
    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapRow] { groupKeyVaultWrapRows }
    func fetchAccountPubkey(accountID: UUID) async throws -> String? { pubkeys[accountID] }
    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputRow] { rotationReSealInputRows }

    /// Return the person's recorded `vault_key` wrap (base64) from the put-wraps log, or `nil` — so the
    /// owner-path tests that enrol via this mock can recover the content key the vault-first way. When
    /// a test wants to force the "no vault wrap → fall back" branch, leave `vaultWrapsEnabled = false`.
    var vaultWrapsEnabled = true
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> String? {
        guard vaultWrapsEnabled else { return nil }
        return contentKeyWraps
            .filter { $0.personID == personID }
            .flatMap { $0.wraps }
            .last(where: { $0.wrappedUnder == .vaultKey })?
            .wrappedContentKeyBase64
    }

    /// Canned exposure rows for `list_my_people_click_exposure` (migration 0019). Default empty so the
    /// suites that never exercise the content-key re-wrap are unaffected; a re-wrap test seeds the rows.
    var peopleClickExposureRows: [PersonClickExposureRow] = []
    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow] { peopleClickExposureRows }
}
