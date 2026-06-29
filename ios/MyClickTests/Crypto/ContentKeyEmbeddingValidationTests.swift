import XCTest
import CryptoKit
@testable import MyClick

/// Tests for issue #507 — validate content-key-opens-embedding at the cross-Click opt-in wrap-write site,
/// plus the owner-side heal of already-persisted divergent wraps (PROTOCOL.md §6.3).
///
/// ## The bug class
///
/// A cross-Click opt-in recovers an owned person's content key (vault-first) and wraps it under the TARGET
/// Click's group key. If the recovered content key has DIVERGED from the one the person's EMBEDDING was
/// sealed under — the #472/#337 / dev-rig-reset class — the persisted wrap OPENS under the group key on a
/// peer's read (`contentProbe=open`) yet yields a content key that does NOT open the embedding, so the
/// person silently lands in `undecryptablePersonIDs` (`decryptRoster.undecryptablePerson`) on every other
/// member's device. `GroupKeyContentValidator` (issue #503) cannot catch it — the freshly-written content
/// wrap trivially opens under the group key; the unchecked relationship is content-key → embedding.
///
/// ## How the divergence is modelled
///
/// `enrolOwnedPerson` seals the embedding + writes a CORRECT vault wrap (under content key K2). The test
/// then OVERWRITES the vault wrap with a wrap of a DIFFERENT content key K1 (`seedVaultWrap`) — exactly the
/// stale/duplicate-source-Click state where the vault wrap and the embedding diverged. The vault-first
/// recovery then recovers K1 (the wrap unwraps cleanly), but K1 does not open the embedding sealed under K2.
final class ContentKeyEmbeddingValidationTests: XCTestCase {

    private func makeCore(api: KeyDistributionApi) -> (CryptoCore, IdentityKeyStore, VaultKeyStore) {
        let suffix = UUID().uuidString
        let idStore = IdentityKeyStore(account: "ck507.id.\(suffix)")
        let vaultStore = VaultKeyStore(account: "ck507.vault.\(suffix)")
        let core = CryptoCore(
            identityKeyStore: idStore,
            vaultKeyStore: vaultStore,
            storagePort: ApiClientStoragePort(api: api))
        return (core, idStore, vaultStore)
    }

    // MARK: - Validator unit behaviour

    /// The validator returns true for the correct content key, false for a divergent one, and true for the
    /// no-witness carve-out (no embedding to test against).
    func test_validator_correctKeyOpens_divergentDoesNot_noWitnessValidatesTrivially() throws {
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())
        let correctCK = try vault.newPersonContentKey()
        let divergentCK = try vault.newPersonContentKey()
        let personID = UUID()
        let clickID = UUID()
        let embeddingCT = try vault.encryptTemplate(Data("FACE".utf8), with: correctCK)
        let row = RosterCiphertextEntry(
            personID: personID, templateIndex: 0, embeddingCiphertext: embeddingCT,
            modelVersion: "mfn-v1", groupKeyVersionID: UUID(), wrappedContentKey: Data([0x01]))

        XCTAssertTrue(ContentKeyEmbeddingValidator.keyOpensEmbedding(
            correctCK, forPerson: personID, against: [row], clickID: clickID),
            "the correct content key opens the embedding")
        XCTAssertFalse(ContentKeyEmbeddingValidator.keyOpensEmbedding(
            divergentCK, forPerson: personID, against: [row], clickID: clickID),
            "a divergent content key does NOT open the embedding (issue #507)")
        // No row for this person → no witness → validated (the carve-out, mirrors #503).
        XCTAssertTrue(ContentKeyEmbeddingValidator.keyOpensEmbedding(
            divergentCK, forPerson: UUID(), against: [row], clickID: clickID),
            "a person with no embedding witness validates trivially (no-witness carve-out)")
    }

    // MARK: - Prevention: the opt-in REFUSES to persist a divergent wrap (STEP 2)

    /// THE GUARD (issue #507). With a DIVERGENT vault wrap (holds K1 while the embedding is sealed under K2),
    /// `recoverOwnedContentKey` — the recovery seam the cross-Click opt-in calls before the wrap-write —
    /// must THROW `DivergentContentKeyError` rather than hand back a key that opens no face. So no dud wrap
    /// is ever persisted under the target Click.
    func test_recoverOwnedContentKey_refusesDivergentKey_throwsRatherThanReturnADudKey() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        // Enrol the owned person: embedding sealed under the CORRECT content key K2, plus a correct vault wrap.
        let childID = UUID()
        try await core.enrolOwnedPerson(personID: childID, templates: [Data("CHILD-FACE".utf8)], modelVersion: "mfn-v1")

        // Opt the child into the owner's SOURCE (home) Click, so the source roster carries the embedding —
        // the witness the validator reads.
        let sourceClickID = UUID()
        let sourceGroupKey = GroupKey.generate()
        let sourceV1 = try await core.groupKeyService().createAndDistribute(
            clickID: sourceClickID, groupKey: sourceGroupKey,
            members: [(api.currentAccountID, try core.ownIdentityPublicKey())])
        api.optins[sourceClickID] = [childID]
        // Re-wrap the CORRECT content key into the source Click so the roster row exists for the witness.
        let correctCK = try core.vaultCrypto().unwrapContentKeyFromVault(try await firstVaultWrap(api: api, personID: childID))
        try await core.groupKeyService().optInPerson(
            personID: childID, contentKey: correctCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: sourceV1.versionID, key: sourceGroupKey, version: sourceV1.version))

        // NOW DIVERGE: overwrite the vault wrap with a wrap of a DIFFERENT content key K1 (a real, openable
        // wrap — but K1 does not open the embedding sealed under K2). This is the #472/#337 / reset state.
        let divergentCK = try core.vaultCrypto().newPersonContentKey()
        let divergentVaultWrap = try core.vaultCrypto().wrapContentKeyUnderVault(divergentCK)
        api.seedVaultWrap(personID: childID, base64: divergentVaultWrap.base64EncodedString())

        // The recovery seam must REFUSE the divergent key — fail loud, never return a dud key to wrap.
        do {
            _ = try await core.recoverOwnedContentKey(personID: childID, fromFamilyClick: sourceClickID)
            XCTFail("recoverOwnedContentKey must throw DivergentContentKeyError on a divergent vault wrap (#507)")
        } catch let error as CryptoCore.DivergentContentKeyError {
            XCTAssertEqual(error.personID, childID)
            XCTAssertEqual(error.clickID, sourceClickID)
        }
    }

    /// The happy path is UNCHANGED: with a correct (non-divergent) vault wrap, `recoverOwnedContentKey`
    /// returns the canonical key that opens the embedding, and the opt-in proceeds.
    func test_recoverOwnedContentKey_happyPath_returnsKeyThatOpensEmbedding() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let childID = UUID()
        let templates = [Data("CHILD-FACE-0".utf8)]
        try await core.enrolOwnedPerson(personID: childID, templates: templates, modelVersion: "mfn-v1")

        let sourceClickID = UUID()
        let sourceGroupKey = GroupKey.generate()
        let sourceV1 = try await core.groupKeyService().createAndDistribute(
            clickID: sourceClickID, groupKey: sourceGroupKey,
            members: [(api.currentAccountID, try core.ownIdentityPublicKey())])
        api.optins[sourceClickID] = [childID]
        let correctCK = try core.vaultCrypto().unwrapContentKeyFromVault(try await firstVaultWrap(api: api, personID: childID))
        try await core.groupKeyService().optInPerson(
            personID: childID, contentKey: correctCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: sourceV1.versionID, key: sourceGroupKey, version: sourceV1.version))

        let recovered = try await core.recoverOwnedContentKey(personID: childID, fromFamilyClick: sourceClickID)
        // The recovered key opens the embedding.
        let embeddingCT = try await firstEmbeddingCiphertext(api: api, clickID: sourceClickID, personID: childID)
        let opened = try core.vaultCrypto().decryptTemplate(try XCTUnwrap(embeddingCT), with: recovered)
        XCTAssertEqual(opened, templates[0], "the happy-path recovery returns the key that opens the embedding")
    }

    // MARK: - Heal: re-wrap an already-persisted divergent wrap (STEP 3)

    /// THE HEAL (issue #507). A divergent wrap has ALREADY been persisted under a peer Click (a pre-fix
    /// opt-in). The peer cannot read the face (`undecryptablePersonIDs`). The OWNER runs the heal:
    /// `healOwnedPersonContentKeyWraps` recovers the vault-canonical key, detects the divergent wrap, and
    /// RE-WRAPS it correctly. After the heal, the peer decrypts the face — no re-enrolment.
    func test_heal_reWrapsDivergentPeerWrap_soPeerCanReadAfter() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()
        let ownerID = api.currentAccountID

        // Owner enrols the child (embedding under correct K2 + correct vault wrap).
        let childID = UUID()
        let templates = [Data("CHILD-FACE-A".utf8)]
        try await core.enrolOwnedPerson(personID: childID, templates: templates, modelVersion: "mfn-v1")
        let correctCK = try core.vaultCrypto().unwrapContentKeyFromVault(try await firstVaultWrap(api: api, personID: childID))

        // A PEER Click the owner administers, with a member B who will try to read the child.
        let peerClickID = UUID()
        let memberB = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        let memberBID = UUID()
        let peerGroupKey = GroupKey.generate()
        let v1 = try await core.groupKeyService().createAndDistribute(
            clickID: peerClickID, groupKey: peerGroupKey,
            members: [(ownerID, try core.ownIdentityPublicKey()), (memberBID, memberB.publicKey)])
        api.optins[peerClickID] = [childID]

        // Persist a DIVERGENT content-key wrap under the peer Click (the pre-fix dud wrap): wrap a WRONG
        // content key K1 under the peer group key. It opens under the group key but K1 != the embedding's key.
        let divergentCK = try core.vaultCrypto().newPersonContentKey()
        let dudWrap = try BlobCrypto.wrap(divergentCK, under: peerGroupKey.symmetricKey)
        try await Backend_storeGroupWrap(api: api, personID: childID, versionID: v1.versionID, wrap: dudWrap)

        // BEFORE the heal: member B holds the group key, unwraps the (dud) content key, but the embedding
        // open fails → the child is UNDECRYPTABLE for B.
        api.currentAccountID = memberBID
        let before = try await core.groupKeyService().decryptRoster(clickID: peerClickID, identity: memberB)
        XCTAssertTrue(before.roster[childID] == nil, "before heal: the peer cannot decrypt the divergent-wrapped face")
        XCTAssertTrue(before.undecryptablePersonIDs.contains(childID),
                      "before heal: the face is flagged undecryptable (held the key, embedding won't open) (#457/#507)")

        // THE HEAL runs as the OWNER (the only holder of the canonical content key).
        api.currentAccountID = ownerID
        let healed = await core.healOwnedPersonContentKeyWraps(forClick: peerClickID, ownedPersonIDs: [childID])
        XCTAssertEqual(healed, 1, "exactly one divergent (person, version) wrap was re-written")

        // The persisted wrap now carries the CORRECT content key.
        let healedWrapB64 = try XCTUnwrap(api.groupContentWrapBase64(personID: childID, versionID: v1.versionID))
        let healedCK = try BlobCrypto.unwrap(try XCTUnwrap(Data(base64Encoded: healedWrapB64)), under: peerGroupKey.symmetricKey)
        XCTAssertEqual(healedCK.withUnsafeBytes { Data($0) }, correctCK.withUnsafeBytes { Data($0) },
                       "the heal re-wrapped the vault-canonical content key")

        // AFTER the heal: member B decrypts the child's exact templates.
        api.currentAccountID = memberBID
        let after = try await core.groupKeyService().decryptRoster(clickID: peerClickID, identity: memberB)
        XCTAssertEqual(after.roster[childID], templates, "after heal: the peer recognises the previously-broken face")
        XCTAssertFalse(after.undecryptablePersonIDs.contains(childID), "after heal: the face is no longer undecryptable")
    }

    /// The heal is IDEMPOTENT and leaves a GOOD wrap untouched: a Click whose wraps already open the
    /// embedding heals nothing (re-running is a cheap no-op).
    func test_heal_leavesGoodWrapsUntouched_isIdempotent() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()
        let ownerID = api.currentAccountID

        let childID = UUID()
        try await core.enrolOwnedPerson(personID: childID, templates: [Data("FACE".utf8)], modelVersion: "mfn-v1")
        let correctCK = try core.vaultCrypto().unwrapContentKeyFromVault(try await firstVaultWrap(api: api, personID: childID))

        let clickID = UUID()
        let groupKey = GroupKey.generate()
        let v1 = try await core.groupKeyService().createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(ownerID, try core.ownIdentityPublicKey())])
        api.optins[clickID] = [childID]
        // A CORRECT wrap (the canonical key under the group key).
        try await core.groupKeyService().optInPerson(
            personID: childID, contentKey: correctCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version))
        let before = try XCTUnwrap(api.groupContentWrapBase64(personID: childID, versionID: v1.versionID))

        let healed = await core.healOwnedPersonContentKeyWraps(forClick: clickID, ownedPersonIDs: [childID])
        XCTAssertEqual(healed, 0, "a good wrap is left untouched — nothing to heal")
        XCTAssertEqual(api.groupContentWrapBase64(personID: childID, versionID: v1.versionID), before,
                       "the good wrap bytes are unchanged (idempotent)")
    }

    // MARK: - Helpers

    private func firstVaultWrap(api: StatefulKeyDistributionApi, personID: UUID) async throws -> Data {
        try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(api.vaultWrapBase64(personID: personID))))
    }

    /// Read back the person's embedding ciphertext from a Click roster (the witness the validator uses).
    private func firstEmbeddingCiphertext(api: StatefulKeyDistributionApi, clickID: UUID, personID: UUID) async throws -> Data? {
        let port = ApiClientStoragePort(api: api)
        let rows = try await port.fetchRosterCiphertext(clickID: clickID)
        return rows.first(where: { $0.personID == personID })?.embeddingCiphertext
    }

    /// Persist a raw group content-key wrap directly via the Storage Port (the wrap-write the opt-in does),
    /// to seed a pre-fix DUD wrap on the server without going through the now-guarded recovery path.
    private func Backend_storeGroupWrap(api: StatefulKeyDistributionApi, personID: UUID, versionID: UUID, wrap: Data) async throws {
        let port = ApiClientStoragePort(api: api)
        try await port.storeGroupContentKeyWrap(personID: personID, groupKeyVersionID: versionID, wrappedContentKey: wrap)
    }
}
