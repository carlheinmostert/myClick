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

    /// The group-key-sealed PII migration 0031 re-seals on rotation, modelled as the opaque base64
    /// the server stores. clickID -> Click name ciphertext.
    private var clickNameCiphertext: [UUID: String] = [:]
    /// (versionID, accountID) -> member-name ciphertext (per-version, as the membership row carries it).
    private var memberNameCiphertext: [VersionAccount: String] = [:]
    /// (clickID, accountID) -> the latest (version, ciphertext) for a member's name — what
    /// `fetchRotationReSealInputs` returns and a re-seal test asserts the rotation bumped.
    private var memberNameLatest: [MemberKey: (version: Int, ciphertext: String)] = [:]
    struct MemberKey: Hashable { let clickID: UUID; let accountID: UUID }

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
        memberWraps: [MemberWrap], rewrappedContentKeys: [RewrappedContentKey],
        nameReseals: GroupNameReseals, removedAccountID: UUID?
    ) async throws -> UUID {
        // migration 0009/0031: new_version must exceed expected_version.
        guard newVersion > expectedVersion else {
            throw RpcError.invalid("new_version (\(newVersion)) must be > expected_version (\(expectedVersion))")
        }
        // migration 0009/0031: optimistic concurrency — the live max version must equal expected.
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
        // migration 0031: re-seal the group-key-sealed PII under the new version (server stores
        // only the ciphertext the admin device computed). Click name + each member's name.
        if let click = nameReseals.clickNameCiphertextBase64 { clickNameCiphertext[clickID] = click }
        for m in nameReseals.members {
            memberNameCiphertext[VersionAccount(versionID: versionID, accountID: m.accountID)] = m.nameCiphertextBase64
            memberNameLatest[MemberKey(clickID: clickID, accountID: m.accountID)] =
                (version: m.nameVersion, ciphertext: m.nameCiphertextBase64)
        }
        // migration 0031: defence-in-depth — delete the removed member's group-key wraps across ALL
        // versions of this click, so even an old-version fetch can't return a wrap to them (the real
        // guarantee is the new version they never receive; this also removes the stale wraps).
        if let removed = removedAccountID {
            let clickVersionIDs = Set(versions.filter { $0.clickID == clickID }.map(\.id))
            for vid in clickVersionIDs {
                groupKeyWraps[VersionAccount(versionID: vid, accountID: removed)] = nil
                membersByVersion[vid]?.remove(removed)
            }
        }
        return versionID
    }

    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputRow] {
        // migration 0031: admin-gated read of the names/pubkeys the admin device re-seals under the
        // new version. One row per ACTIVE member; the Click name scalar repeats on every row. This
        // double scopes "active members" to the current-version member set (the §2 key-possession
        // definition the rest of this double already uses), minus anyone already dropped.
        let clickName = clickNameCiphertext[clickID]
        return currentMembers(of: clickID)
            .sorted(by: { $0.uuidString < $1.uuidString })
            .map { account in
                let latest = memberNameLatest[MemberKey(clickID: clickID, accountID: account)]
                return RotationReSealInputRow(
                    clickNameCiphertextBase64: clickName,
                    accountID: account,
                    identityPublicKeyBase64: pubkeys[account],
                    memberNameCiphertextBase64: latest?.ciphertext,
                    memberNameVersion: latest?.version)
            }
    }

    /// Test accessor: the Click name ciphertext currently stored (base64), so a re-seal test can
    /// assert the rotation replaced it under the new key.
    func clickNameCiphertextBase64(clickID: UUID) -> String? { clickNameCiphertext[clickID] }
    /// Test accessor: the latest (version, ciphertext) stored for a member's name.
    func memberNameLatest(clickID: UUID, accountID: UUID) -> (version: Int, ciphertext: String)? {
        memberNameLatest[MemberKey(clickID: clickID, accountID: accountID)]
    }
    /// Test mutator: seed a member's name ciphertext + version (the state the admin device reads
    /// pre-rotation via `fetchRotationReSealInputs`).
    func seedMemberName(clickID: UUID, accountID: UUID, ciphertextBase64: String, version: Int) {
        memberNameLatest[MemberKey(clickID: clickID, accountID: accountID)] = (version, ciphertextBase64)
    }
    /// Test mutator: seed the Click name ciphertext (under the current group key).
    func seedClickName(clickID: UUID, ciphertextBase64: String) {
        clickNameCiphertext[clickID] = ciphertextBase64
    }

    /// Test mutator (#457): seed a CORRUPT group content-key wrap for `(personID, versionID)` — opaque
    /// bytes that are NOT a valid wrap of the person's content key under the version's group key. This is
    /// the on-server shape of an orphaned / corrupt enrolment: the row's version IS one the member holds
    /// (so the roster fetch returns the row), but `BlobCrypto.unwrap` of this garbage throws. It must also
    /// have an embedding slot to be returned by `fetchRosterCiphertext`; the caller seeds that with
    /// `storeEmbedding` + `optins`. The fail-loud detection must put this person in
    /// `undecryptablePersonIDs` (held the version, content key won't open), NOT silently drop them.
    func seedCorruptGroupContentWrap(personID: UUID, versionID: UUID, garbageBase64: String) {
        groupContentWraps[PersonVersion(personID: personID, versionID: versionID)] = garbageBase64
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

    /// When set, EVERY `fetchRosterCiphertext` throws this BEFORE returning — to exercise the witness-read
    /// failure path (issue #496/#507, F1): a transient roster-read outage must NOT relax the C5 validation.
    /// Default `nil` leaves the happy path untouched. Set per test.
    var fetchRosterError: Error?
    /// When set, `listMyPeopleClickExposure` throws this — to exercise the exposure-enumeration failure path.
    var listExposureError: Error?

    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextRow] {
        if let fetchRosterError { throw fetchRosterError }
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

    // MARK: - Group-key vault escrow (migration 0054, ADR-0019 Option B)

    /// (versionID, accountID) -> the group key wrapped under THAT account's vault key (base64). The
    /// escrow store, keyed exactly like `group_key_wrap` but written under the vault key, not the
    /// identity key — so it survives an identity-key swap. `put` writes for `currentAccountID`
    /// (the real RPC writes for `auth.uid()`).
    private var groupKeyVaultWraps: [VersionAccount: String] = [:]

    /// Model `put_group_key_vault_wrap` (0054): escrow the CURRENT account's group-key vault wrap for
    /// one version. The real RPC is admin-gated on the resolved Click AND writes only for `auth.uid()`;
    /// this double resolves the Click via the version row and applies the same is-current-member gate
    /// the rest of this double uses for the admin/member predicates (faithful to the contract that
    /// matters to the crypto: only a member of the version's Click escrows, keyed to that account).
    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: String) async throws {
        guard let row = versionRow(groupKeyVersionID) else {
            throw RpcError.invalid("put_group_key_vault_wrap: unknown group_key_version_id")
        }
        guard isMember(currentAccountID, of: row.clickID) else {
            throw RpcError.invalid("put_group_key_vault_wrap: caller is not a member/admin of the click")
        }
        groupKeyVaultWraps[VersionAccount(versionID: groupKeyVersionID, accountID: currentAccountID)] = wrappedGroupKey
    }

    /// Model `fetch_my_group_key_vault_wraps` (0054): the CURRENT account's escrowed vault wraps for a
    /// Click, all versions, ordered by version. Member-gated, like `fetch_my_group_key_wraps`. Crucially
    /// this read does NOT depend on the identity key at all — it is what lets recovery work AFTER an
    /// identity-key swap, when `fetchMyGroupKeyWraps` (identity-keyed) returns nothing openable.
    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapRow] {
        guard isMember(currentAccountID, of: clickID) else { return [] }
        return versions
            .filter { $0.clickID == clickID }
            .sorted { $0.version < $1.version }
            .compactMap { vr -> GroupKeyVaultWrapRow? in
                guard let wrapped = groupKeyVaultWraps[VersionAccount(versionID: vr.id, accountID: currentAccountID)]
                else { return nil }
                return GroupKeyVaultWrapRow(groupKeyVersionID: vr.id, version: vr.version, wrappedGroupKeyBase64: wrapped)
            }
    }

    /// Test accessor: the escrowed group-key vault wrap stored for (account, version), base64 — so a
    /// test can assert backup wrote it (and under which version), independent of the recovery read.
    func groupKeyVaultWrapBase64(versionID: UUID, accountID: UUID) -> String? {
        groupKeyVaultWraps[VersionAccount(versionID: versionID, accountID: accountID)]
    }

    func fetchAccountPubkey(accountID: UUID) async throws -> String? { pubkeys[accountID] }
    var pubkeys: [UUID: String] = [:]

    /// Model `list_my_people_click_exposure` (migration 0019): one (person, Click) row per approved opt-in,
    /// derived from the same `optins` state the roster read uses — so a person opted into several Clicks
    /// enumerates all of them. The content-key re-wrap keeps ONLY the ids, and adds the home Click itself,
    /// so whether this includes the family Click is immaterial to the wrap set (the real RPC excludes it).
    /// Only opaque ids + inert fields are returned; the re-wrap never reads the name/category/state here.
    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow] {
        if let listExposureError { throw listExposureError }
        var rows: [PersonClickExposureRow] = []
        for (clickID, persons) in optins {
            for personID in persons {
                rows.append(PersonClickExposureRow(
                    personID: personID,
                    personNameCiphertextBase64: nil,
                    nameNeedsBackfill: false,
                    clickID: clickID,
                    clickNamePlaceholder: "Click",
                    clickNameCiphertextBase64: nil,
                    clickNameNeedsBackfill: false,
                    clickCategory: .peer,
                    optinState: .approved,
                    iAdmin: false))
            }
        }
        return rows
    }

    /// Model `fetch_my_person_vault_wrap` (0029): the owner-private vault wrap recorded at
    /// `putContentKeyWraps`, returned as base64 (or nil when none). The real RPC is is_guardian-gated;
    /// this double trusts the caller is the owner (the same simplification the other fetches make for
    /// `currentAccountID`), since the vault-recovery tests drive it as the owner.
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> String? { vaultWraps[personID] }

    /// Test mutator: drop a person's vault wrap, to simulate the "vault wrap somehow absent" fallback
    /// branch (the recovery must then fall back to the home-Click group-key path).
    func clearVaultWrap(personID: UUID) { vaultWraps[personID] = nil }

    /// Test mutator (#496/#507): overwrite a person's vault wrap with arbitrary base64 — e.g. a DIVERGENT
    /// wrap (a fresh content key wrapped under the vault key) so the vault-first recovery yields a key that
    /// does NOT open the person's embeddings, exercising the write-time validation guard.
    func seedVaultWrap(personID: UUID, wrapBase64: String) { vaultWraps[personID] = wrapBase64 }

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
