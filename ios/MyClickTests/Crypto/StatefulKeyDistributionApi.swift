import Foundation
@testable import MyClick

/// A **stateful** test double for the family-6 `KeyDistributionApi` (data-model.md §7.7),
/// modelling enough of migration 0009's server behaviour to exercise the group-key ratchet
/// end-to-end: distribution, the `.group` content-key indirection, member roster fetch, and
/// rotation/revocation with the optimistic-concurrency guard (PROTOCOL.md §6, §9).
///
/// The record-only `MockKeyDistributionApi` is kept for the owner-path tests; this double is
/// for the multi-member round-trips where the server's *state* matters (who holds which
/// version, which roster wraps exist under which version, and the stale-version rejection).
///
/// It is faithful to the server contract, not the server implementation: it stores opaque
/// base64 + ids (exactly what crosses the real RPC boundary, never plaintext) and applies
/// the same predicates that matter to the crypto — per-(version, account) group-key wraps,
/// per-(person, version) content-key group wraps, and `rotate_group_key`'s
/// `expected_version` check (migration 0009).
final class StatefulKeyDistributionApi: KeyDistributionApi {

    /// The account whose view `fetchMyGroupKeyWraps` returns — the "current member". Set this
    /// per test to read the store as a particular member (the server uses `auth.uid()`).
    var currentAccountID: UUID

    init(currentAccountID: UUID = UUID()) {
        self.currentAccountID = currentAccountID
    }

    // MARK: - Modelled server state

    struct GroupKeyVersionRow { let id: UUID; let clickID: UUID; let version: Int }
    /// (versionID, accountID) -> wrapped group key (base64).
    private var groupKeyWraps: [VersionAccount: String] = [:]
    private var versions: [GroupKeyVersionRow] = []
    /// versionID -> clickID/version lookup.
    private func versionRow(_ id: UUID) -> GroupKeyVersionRow? { versions.first { $0.id == id } }

    struct VersionAccount: Hashable { let versionID: UUID; let accountID: UUID }

    /// person -> templateIndex -> embedding ciphertext (base64).
    private var embeddings: [UUID: [Int: String]] = [:]
    /// person -> modelVersion (last written).
    private var personModelVersion: [UUID: String] = [:]
    /// person -> vault wrap (base64). The owner-private wrap; not returned to members.
    private var vaultWraps: [UUID: String] = [:]
    /// (person, versionID) -> group content-key wrap (base64).
    private var groupContentWraps: [PersonVersion: String] = [:]
    struct PersonVersion: Hashable { let personID: UUID; let versionID: UUID }

    /// Which persons are approved-opt-in to which click (the §7.3 roster scope). Tests set
    /// this to say "this child is on this Click's roster".
    var optins: [UUID: Set<UUID>] = [:]   // clickID -> personIDs

    /// Click membership, the `is_member` gate migration 0009 puts on the two fetch RPCs.
    /// Distribution/rotation update this from the member wraps installed for a version (a
    /// member, canonically, is "whoever the current group-key version is wrapped for" — §2);
    /// a member dropped from a rotation is no longer in this set, so their roster/group-key
    /// fetches are rejected (the access half of revocation, §9.1; the crypto half is the
    /// rotated key). The current member is the max-version member set.
    private var membersByVersion: [UUID: Set<UUID>] = [:]   // versionID -> accountIDs wrapped for

    /// The current members of a click = whoever the LATEST version was wrapped for (§2
    /// "membership is defined by key possession ... the current group-key version has been
    /// wrapped for your identity key").
    private func currentMembers(of clickID: UUID) -> Set<UUID> {
        guard let latest = versions.filter({ $0.clickID == clickID }).max(by: { $0.version < $1.version })
        else { return [] }
        return membersByVersion[latest.id] ?? []
    }

    private func isMember(_ accountID: UUID, of clickID: UUID) -> Bool {
        currentMembers(of: clickID).contains(accountID)
    }

    // MARK: - Embedding + content-key wraps (guardian path)

    @discardableResult
    func storeEmbedding(
        personID: UUID, templateIndex: Int, ciphertextBase64: String, modelVersion: String
    ) async throws -> UUID {
        embeddings[personID, default: [:]][templateIndex] = ciphertextBase64
        personModelVersion[personID] = modelVersion
        return UUID()
    }

    /// Model `reenroll_person` (family 2, migration 0006): delete the person's embedding rows so a
    /// fresh `store_embedding` set lands in clean slots. The content-key wraps (vault + group) are
    /// NOT touched — `reenroll_person` deletes only `embedding` rows — so the recovered content key
    /// keeps working. This double doesn't conform to the person API; the test wires its mock
    /// `reenroll` to call this so the re-enrolment clear lands in the SAME modelled DB the embeddings
    /// live in (the real server hits one Postgres for both RPCs). Test accessor.
    func clearEmbeddings(personID: UUID) {
        embeddings[personID] = nil
    }

    /// Test accessor: the number of embedding slots currently stored for a person (after upserts /
    /// clears), so a test can assert a SHORTER re-synced set actually dropped the orphaned slots.
    func embeddingSlotCount(personID: UUID) -> Int { embeddings[personID]?.count ?? 0 }

    @discardableResult
    func putContentKeyWraps(personID: UUID, wraps: [ContentKeyWrap]) async throws -> Int {
        for w in wraps {
            switch w.wrappedUnder {
            case .vaultKey:
                vaultWraps[personID] = w.wrappedContentKeyBase64
            case .groupKey:
                guard let vid = w.groupKeyVersionID else {
                    throw NSError(domain: "Stateful", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "group wrap requires group_key_version_id"])
                }
                groupContentWraps[PersonVersion(personID: personID, versionID: vid)] = w.wrappedContentKeyBase64
            }
        }
        return wraps.count
    }

    // MARK: - Distribution + rotation (admin path)

    @discardableResult
    func distributeGroupKey(clickID: UUID, version: Int, memberWraps: [MemberWrap]) async throws -> UUID {
        let versionID = ensureVersion(clickID: clickID, version: version)
        for mw in memberWraps {
            groupKeyWraps[VersionAccount(versionID: versionID, accountID: mw.accountID)] = mw.wrappedGroupKeyBase64
            membersByVersion[versionID, default: []].insert(mw.accountID)
        }
        return versionID
    }

    @discardableResult
    func rotateGroupKey(
        clickID: UUID, expectedVersion: Int, newVersion: Int,
        memberWraps: [MemberWrap], rewrappedContentKeys: [RewrappedContentKey]
    ) async throws -> UUID {
        // migration 0009: new_version must exceed expected_version.
        guard newVersion > expectedVersion else {
            throw RpcError.invalid("new_version (\(newVersion)) must be > expected_version (\(expectedVersion))")
        }
        // migration 0009: optimistic concurrency — the live max version must equal expected.
        let currentMax = versions.filter { $0.clickID == clickID }.map(\.version).max() ?? 0
        guard currentMax == expectedVersion else {
            throw RpcError.staleRotation(expected: expectedVersion, current: currentMax)
        }
        let versionID = ensureVersion(clickID: clickID, version: newVersion)
        for mw in memberWraps {
            groupKeyWraps[VersionAccount(versionID: versionID, accountID: mw.accountID)] = mw.wrappedGroupKeyBase64
            membersByVersion[versionID, default: []].insert(mw.accountID)
        }
        for rw in rewrappedContentKeys {
            groupContentWraps[PersonVersion(personID: rw.personID, versionID: versionID)] = rw.wrappedContentKeyBase64
        }
        return versionID
    }

    // MARK: - Member fetch path (gated by currentAccountID)

    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapRow] {
        // migration 0009: is_member-gated. A removed member (not in the current member set)
        // is rejected — the access half of revocation (§9.1).
        guard isMember(currentAccountID, of: clickID) else { return [] }
        return versions
            .filter { $0.clickID == clickID }
            .sorted { $0.version < $1.version }
            .compactMap { vr -> GroupKeyWrapRow? in
                guard let wrapped = groupKeyWraps[VersionAccount(versionID: vr.id, accountID: currentAccountID)]
                else { return nil }  // not wrapped for this member → not returned (a removed member)
                return GroupKeyWrapRow(groupKeyVersionID: vr.id, version: vr.version, wrappedGroupKeyBase64: wrapped)
            }
    }

    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextRow] {
        // migration 0009: is_member-gated. A removed member is rejected (§8.3.1 / §9.1).
        guard isMember(currentAccountID, of: clickID) else { return [] }
        let clickVersionIDs = Set(versions.filter { $0.clickID == clickID }.map(\.id))
        let approved = optins[clickID] ?? []
        var rows: [RosterCiphertextRow] = []
        for personID in approved.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let slots = embeddings[personID] else { continue }
            // Join: every group content-key wrap of this person whose version belongs to this click.
            for (pv, wrappedCK) in groupContentWraps where pv.personID == personID && clickVersionIDs.contains(pv.versionID) {
                for (idx, ciphertext) in slots.sorted(by: { $0.key < $1.key }) {
                    rows.append(RosterCiphertextRow(
                        personID: personID,
                        templateIndex: idx,
                        embeddingCiphertextBase64: ciphertext,
                        modelVersion: personModelVersion[personID],
                        groupKeyVersionID: pv.versionID,
                        wrappedContentKeyBase64: wrappedCK))
                }
            }
        }
        return rows
    }

    func fetchAccountPubkey(accountID: UUID) async throws -> String? { pubkeys[accountID] }
    var pubkeys: [UUID: String] = [:]

    /// Model `fetch_my_person_vault_wrap` (0029): the owner-private vault wrap recorded at
    /// `putContentKeyWraps`, returned as base64 (or nil when none). The real RPC is is_guardian-gated;
    /// this double trusts the caller is the owner (the same simplification the other fetches make for
    /// `currentAccountID`), since the vault-recovery tests drive it as the owner.
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> String? { vaultWraps[personID] }

    /// Test mutator: drop a person's vault wrap, to simulate the "vault wrap somehow absent" fallback
    /// branch (the recovery must then fall back to the home-Click group-key path).
    func clearVaultWrap(personID: UUID) { vaultWraps[personID] = nil }

    /// Test accessor: the owner-private vault wrap stored for a person (base64). The owner
    /// can fetch their own person's vault wrap back; family-6 has no group-less roster fetch,
    /// so the test reads it through the recorded state.
    func vaultWrapBase64(personID: UUID) -> String? { vaultWraps[personID] }

    // MARK: - Helpers

    private func ensureVersion(clickID: UUID, version: Int) -> UUID {
        if let existing = versions.first(where: { $0.clickID == clickID && $0.version == version }) {
            return existing.id
        }
        let row = GroupKeyVersionRow(id: UUID(), clickID: clickID, version: version)
        versions.append(row)
        return row.id
    }

    enum RpcError: Error, Equatable {
        /// Mirrors migration 0009's errcode 40001 stale-rotation rejection (§6.5).
        case staleRotation(expected: Int, current: Int)
        case invalid(String)
    }
}
