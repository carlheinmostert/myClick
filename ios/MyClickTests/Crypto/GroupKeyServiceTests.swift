import XCTest
import CryptoKit
@testable import MyClick

/// End-to-end tests for the per-Click group-key ratchet (PROTOCOL.md §6, §9).
///
/// These drive all three roles — admin (create/rotate/distribute), guardian (opt-in →
/// `.group` wrap), member (fetch + decrypt roster) — through the **stateful** family-6
/// double, so the round-trips exercise real server-shaped state: distribution reaches the
/// right member, the `.group` indirection lets a member decrypt an opted-in child, a
/// NON-member cannot, and rotation/revocation re-keys the remaining members while locking
/// out the removed one. The server-can't-decrypt invariant (§5.2) is preserved throughout —
/// everything crossing the port is opaque ciphertext + ids.
final class GroupKeyServiceTests: XCTestCase {

    // Software identity keys (the SE path is device-only; the sim uses the software
    // fallback, exactly as the other crypto tests do).
    private func makeIdentity() -> IdentityKey {
        IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
    }

    /// A person enrolled by a guardian: a single content key + one embedding, already sealed
    /// owner-side. Returns the content key (so the test can opt them in) and the ciphertext.
    private func enrol(_ embedding: Data, vault: VaultCryptoService) throws -> (contentKey: SymmetricKey, ciphertext: Data) {
        let ck = try vault.newPersonContentKey()
        let ct = try vault.encryptTemplate(embedding, with: ck)
        return (ck, ct)
    }

    // MARK: - Distribution round-trip (§6.2): a member unwraps the group key with its identity key

    func test_distribute_memberUnwrapsGroupKey() async throws {
        let admin = makeIdentity()
        let member = makeIdentity()
        let adminID = UUID(), memberID = UUID()
        let clickID = UUID()

        let api = StatefulKeyDistributionApi()
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)

        // Admin mints v1 and distributes it to both members (wrapped under each pubkey).
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID,
            groupKey: groupKey,
            members: [(adminID, admin.publicKey), (memberID, member.publicKey)])
        XCTAssertEqual(v1.version, 1)

        // The member fetches and unwraps its wrap → recovers the SAME group key.
        api.currentAccountID = memberID
        let held = try await service.fetchHeldGroupKeys(clickID: clickID, identity: member)
        XCTAssertEqual(held.count, 1)
        XCTAssertEqual(held[v1.versionID]?.key, groupKey)       // byte-for-byte the group key
    }

    // MARK: - Admit distributes the CURRENT key (§6.2): no rotation, new member recovers the SAME key

    func test_admit_distributesCurrentKey_newMemberRecoversIt_noRotation() async throws {
        let admin = makeIdentity()
        let newcomer = makeIdentity()
        let adminID = UUID(), newcomerID = UUID()
        let clickID = UUID()

        let api = StatefulKeyDistributionApi()
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)

        // The new member has published an identity key (the wrap target the admin fetches).
        api.pubkeys[newcomerID] = newcomer.publicKey.x963Representation.base64EncodedString()

        // Admin mints v1 and holds it; the newcomer is NOT yet wrapped for it.
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(adminID, admin.publicKey)])
        XCTAssertEqual(v1.version, 1)

        // Before admit: the newcomer holds nothing.
        api.currentAccountID = newcomerID
        let before = try await service.fetchHeldGroupKeys(clickID: clickID, identity: newcomer)
        XCTAssertTrue(before.isEmpty)

        // Admit: distribute the CURRENT version (v1) to the newcomer — one wrap, no rotation.
        try await service.distributeCurrentKey(
            toNewMember: newcomerID,
            currentVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version),
            inClick: clickID)

        // The newcomer now recovers the SAME group key, still at version 1 (no rotation happened).
        let held = try await service.fetchHeldGroupKeys(clickID: clickID, identity: newcomer)
        XCTAssertEqual(held.count, 1)
        XCTAssertEqual(held[v1.versionID]?.key, groupKey)        // byte-for-byte the current key
        XCTAssertEqual(held[v1.versionID]?.version, 1)           // CURRENT version, not bumped

        // The admin's existing wrap is untouched — admit added, never re-keyed.
        api.currentAccountID = adminID
        let adminHeld = try await service.fetchHeldGroupKeys(clickID: clickID, identity: admin)
        XCTAssertEqual(adminHeld[v1.versionID]?.key, groupKey)
    }

    // MARK: - Admit fails loud for a member with no published key (§6.2): never a keyless member

    func test_admit_noPublishedKey_failsLoud() async throws {
        let admin = makeIdentity()
        let adminID = UUID(), newcomerID = UUID()
        let clickID = UUID()

        let api = StatefulKeyDistributionApi()
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        // NOTE: api.pubkeys[newcomerID] is deliberately NOT set — the member never published a key.

        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(adminID, admin.publicKey)])

        do {
            try await service.distributeCurrentKey(
                toNewMember: newcomerID,
                currentVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version),
                inClick: clickID)
            XCTFail("distributing to a member with no published key must fail loud")
        } catch GroupKeyService.DistributeError.noPublishedKey(let accountID) {
            XCTAssertEqual(accountID, newcomerID)
        }
    }

    // MARK: - The `.group` wrap (§6.3): a member decrypts an opted-in child; a non-member cannot

    func test_optIn_memberDecryptsChildEmbedding_nonMemberCannot() async throws {
        let admin = makeIdentity()
        let member = makeIdentity()
        let outsider = makeIdentity()
        let adminID = UUID(), memberID = UUID(), outsiderID = UUID()
        let clickID = UUID()
        let childID = UUID()

        let api = StatefulKeyDistributionApi()
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        // Enrol a child (owner-side) and approve their opt-in to the Click.
        let plaintext = Data("CHILD-FACE-VECTOR".utf8)
        let person = try enrol(plaintext, vault: vault)
        api.optins[clickID] = [childID]
        // Push the child's embedding ciphertext so the roster fetch can return it.
        _ = try await api.storeEmbedding(
            personID: childID, templateIndex: 0,
            ciphertextBase64: person.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")

        // Admin distributes v1 to admin + member (NOT the outsider).
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey,
            members: [(adminID, admin.publicKey), (memberID, member.publicKey)])

        // Guardian opts the child into the Click: add the `.group` wrap of the child's
        // content key under the group key (the embedding + content key are unchanged).
        try await service.optInPerson(
            personID: childID, contentKey: person.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey))

        // The MEMBER decrypts the roster → recovers the child's plaintext embedding.
        api.currentAccountID = memberID
        let decrypted = try await service.decryptRoster(clickID: clickID, identity: member)
        let childTemplates = try XCTUnwrap(decrypted.roster[childID])
        XCTAssertEqual(childTemplates, [plaintext])             // exact plaintext recovered
        XCTAssertTrue(decrypted.undecryptablePersonIDs.isEmpty) // a clean member decrypt flags nobody (#457)

        // The NON-MEMBER (outsider) holds no group key for this Click → cannot decrypt.
        api.currentAccountID = outsiderID
        let outsiderRoster = try await service.decryptRoster(clickID: clickID, identity: outsider)
        XCTAssertTrue(outsiderRoster.roster.isEmpty)            // nothing decryptable for them
        // The version is NOT held by the outsider → the legitimate "not distributed to me" case, NEVER
        // flagged as undecryptable (#457). This is the critical held-vs-not-held distinction.
        XCTAssertTrue(outsiderRoster.undecryptablePersonIDs.isEmpty,
                      "a version-not-held member is the legit fail-closed case, never undecryptable (#457)")
    }

    // MARK: - Fail-loud on a silently-undecryptable enrolment (#457)

    /// THE CORE DETECTION: a person whose row version this member HOLDS, but whose content-key wrap is
    /// corrupt/orphaned (will not open), lands in `undecryptablePersonIDs` — it used to vanish silently
    /// and be treated as a stranger. A second, fully-good person in the same Click decrypts cleanly and
    /// is NOT flagged. This proves cases (a) held-but-won't-open → flagged, and (c) fully-good → not
    /// flagged, side by side, so the detection is shown to discriminate.
    func test_undecryptable_heldVersionButContentKeyWontOpen_isFlagged_goodPersonIsNot() async throws {
        let admin = makeIdentity()
        let member = makeIdentity()
        let adminID = UUID(), memberID = UUID()
        let clickID = UUID()
        let goodChildID = UUID()
        let badChildID = UUID()

        let api = StatefulKeyDistributionApi()
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: api))
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        // A genuinely-good child: enrolled + opted in with a real content-key wrap under the group key.
        let goodPlain = Data("GOOD-CHILD".utf8)
        let good = try enrol(goodPlain, vault: vault)
        // A corrupt child: HAS an embedding slot + IS opted in (so the roster row is returned), but its
        // group content-key wrap will be overwritten with garbage that won't unwrap.
        let badPlain = Data("BAD-CHILD".utf8)
        let bad = try enrol(badPlain, vault: vault)
        api.optins[clickID] = [goodChildID, badChildID]
        _ = try await api.storeEmbedding(personID: goodChildID, templateIndex: 0,
            ciphertextBase64: good.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")
        _ = try await api.storeEmbedding(personID: badChildID, templateIndex: 0,
            ciphertextBase64: bad.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")

        // v1 distributed to admin + member; opt both children in under v1 (real wraps for now).
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey,
            members: [(adminID, admin.publicKey), (memberID, member.publicKey)])
        try await service.optInPerson(personID: goodChildID, contentKey: good.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey))
        try await service.optInPerson(personID: badChildID, contentKey: bad.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey))
        // Now CORRUPT the bad child's group content-key wrap: the member holds v1, so the roster row is
        // returned, but `BlobCrypto.unwrap` of this garbage throws — the orphaned/corrupt enrolment shape.
        api.seedCorruptGroupContentWrap(personID: badChildID, versionID: v1.versionID,
            garbageBase64: Data(repeating: 0xAB, count: 60).base64EncodedString())

        api.currentAccountID = memberID
        let decrypted = try await service.decryptRoster(clickID: clickID, identity: member)

        // (c) the good child decrypts cleanly and is NOT flagged.
        XCTAssertEqual(decrypted.roster[goodChildID], [goodPlain], "the good child decrypts unchanged")
        // (a) the corrupt child held the version but would not open ⇒ flagged, not silently dropped.
        XCTAssertNil(decrypted.roster[badChildID], "the corrupt child contributes no template (fail-closed)")
        XCTAssertEqual(decrypted.undecryptablePersonIDs, [badChildID],
                       "a held-but-undecryptable enrolment is flagged fail-loud (#457)")
    }

    /// CASE (b): a NON-member (the version is NOT held for any of their rows) is the legitimate
    /// "not distributed to me" case and is NEVER flagged undecryptable — even though they decrypt
    /// nothing. This is the load-bearing held-vs-not-held distinction: a false alarm here would fire on
    /// every removed member and every not-yet-shared roster.
    func test_undecryptable_versionNotHeld_isNotFlagged() async throws {
        let admin = makeIdentity()
        let member = makeIdentity()
        let outsider = makeIdentity()
        let adminID = UUID(), memberID = UUID(), outsiderID = UUID()
        let clickID = UUID()
        let childID = UUID()

        let api = StatefulKeyDistributionApi()
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: api))
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let plain = Data("CHILD".utf8)
        let child = try enrol(plain, vault: vault)
        api.optins[clickID] = [childID]
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
            ciphertextBase64: child.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")

        // v1 to admin + member only (NOT the outsider); child opted in.
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey,
            members: [(adminID, admin.publicKey), (memberID, member.publicKey)])
        try await service.optInPerson(personID: childID, contentKey: child.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey))

        // The outsider holds NO version → decrypts nothing → but is NOT flagged (version-not-held).
        api.currentAccountID = outsiderID
        let outsider1 = try await service.decryptRoster(clickID: clickID, identity: outsider)
        XCTAssertTrue(outsider1.roster.isEmpty, "the outsider decrypts nothing (fail-closed)")
        XCTAssertTrue(outsider1.undecryptablePersonIDs.isEmpty,
                      "version-not-held is the legit case, never flagged undecryptable (#457)")
    }

    /// CASE (d): a person with SOME slots failing but at least ONE good slot is a PARTIAL SUCCESS — they
    /// appear in the roster and are NOT flagged. Only a person whose EVERY slot fails is undecryptable.
    /// Built by opting in a two-slot child, then corrupting just ONE slot's embedding ciphertext.
    func test_undecryptable_partialSuccess_oneGoodSlot_isNotFlagged() async throws {
        let admin = makeIdentity()
        let member = makeIdentity()
        let adminID = UUID(), memberID = UUID()
        let clickID = UUID()
        let childID = UUID()

        let api = StatefulKeyDistributionApi()
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: api))
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        // A two-slot child sharing ONE content key (one embedding, many locks). Slot 0 good, slot 1
        // corrupt (garbage embedding ciphertext that won't AES-GCM-open under the content key).
        let slot0Plain = Data("SLOT-0".utf8)
        let contentKey = try vault.newPersonContentKey()
        let slot0CT = try vault.encryptTemplate(slot0Plain, with: contentKey)
        api.optins[clickID] = [childID]
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
            ciphertextBase64: slot0CT.base64EncodedString(), modelVersion: "mfn-v1")
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 1,
            ciphertextBase64: Data(repeating: 0x7C, count: 80).base64EncodedString(), modelVersion: "mfn-v1")

        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey,
            members: [(adminID, admin.publicKey), (memberID, member.publicKey)])
        // ONE real content-key wrap opens BOTH slots' wrap step — slot 1 fails only at the embedding open.
        try await service.optInPerson(personID: childID, contentKey: contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey))

        api.currentAccountID = memberID
        let decrypted = try await service.decryptRoster(clickID: clickID, identity: member)
        // Slot 0 decrypted ⇒ the person is present (partial success) and NOT flagged.
        XCTAssertEqual(decrypted.roster[childID], [slot0Plain], "the one good slot is recovered")
        XCTAssertTrue(decrypted.undecryptablePersonIDs.isEmpty,
                      "partial success (≥1 good slot) is never flagged undecryptable (#457)")
    }

    // MARK: - Fail-loud on a whole-Click orphan (ADR-0019 Option D, #495)

    /// D's orphan signature — the LOST-DEVICE-IDENTITY-KEY case. The account is still a MEMBER (so the
    /// server returns its roster rows AND its wrapped group keys), but the device identity key that those
    /// wraps were sealed under is gone, so EVERY group-key unwrap fails and `held` ends up EMPTY. The Click
    /// HAS opted-in rows but the device holds NO usable group-key version → `groupKeyUnavailable` must be
    /// TRUE (the whole-Click signal D adds), while the per-person #457 set stays empty (no row was ever
    /// `attempted`, since none of their versions were held). Modelled by decrypting with a FRESH identity
    /// key (the new device's key) that did not seal any of the member's wraps.
    func test_groupKeyUnavailable_rowsButNoHeldKey_isFlagged() async throws {
        let admin = makeIdentity()
        let member = makeIdentity()
        let lostKeyDevice = makeIdentity()   // the SAME member account on a new device — a fresh, wrong key
        let adminID = UUID(), memberID = UUID()
        let clickID = UUID()
        let childID = UUID()

        let api = StatefulKeyDistributionApi()
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: api))
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let plain = Data("CHILD".utf8)
        let child = try enrol(plain, vault: vault)
        api.optins[clickID] = [childID]
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
            ciphertextBase64: child.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")

        // v1 to admin + member; child opted in. The member IS a member of the Click.
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey,
            members: [(adminID, admin.publicKey), (memberID, member.publicKey)])
        try await service.optInPerson(personID: childID, contentKey: child.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey))

        // The member account is STILL a member (rows + wraps return), but the device decrypts with a FRESH
        // identity key (lost original) → every group-key unwrap fails → held empty, rows non-empty → orphan.
        api.currentAccountID = memberID
        let orphaned = try await service.decryptRoster(clickID: clickID, identity: lostKeyDevice)
        XCTAssertTrue(orphaned.roster.isEmpty, "the orphaned device decrypts nothing (fail-closed)")
        XCTAssertTrue(orphaned.groupKeyUnavailable,
                      "rows on the wire + no held key for the Click = orphaned, fail-loud (ADR-0019 D, #495)")
        XCTAssertTrue(orphaned.undecryptablePersonIDs.isEmpty,
                      "D is the whole-Click signal; the per-person #457 set stays empty (no version was held)")

        // The SAME member on the ORIGINAL device key is not orphaned — it holds the group key.
        let healthy = try await service.decryptRoster(clickID: clickID, identity: member)
        XCTAssertFalse(healthy.groupKeyUnavailable, "a member holding the key is never orphaned (D)")
        XCTAssertFalse(healthy.roster.isEmpty, "the member decrypts the child")
    }

    /// D must NOT flag an EMPTY roster (no opted-in rows = the legitimate "nobody opted in" case). Even
    /// when the device holds no key, with zero rows there is nothing being silently dropped.
    func test_groupKeyUnavailable_emptyRoster_isNotFlagged() async throws {
        let admin = makeIdentity()
        let member = makeIdentity()
        let outsider = makeIdentity()
        let adminID = UUID(), memberID = UUID(), outsiderID = UUID()
        let clickID = UUID()

        let api = StatefulKeyDistributionApi()
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: api))

        // A Click with members but NOBODY opted in (no rows).
        let groupKey = GroupKey.generate()
        _ = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey,
            members: [(adminID, admin.publicKey), (memberID, member.publicKey)])

        // Even an outsider holding no key is NOT flagged — there are no rows to drop.
        api.currentAccountID = outsiderID
        let outsiderRoster = try await service.decryptRoster(clickID: clickID, identity: outsider)
        XCTAssertTrue(outsiderRoster.roster.isEmpty)
        XCTAssertFalse(outsiderRoster.groupKeyUnavailable,
                       "no rows = nobody opted in = the legitimate case, never flagged orphaned (D)")

        // A member holding the key, also empty roster → not flagged.
        api.currentAccountID = memberID
        let memberRoster = try await service.decryptRoster(clickID: clickID, identity: member)
        XCTAssertFalse(memberRoster.groupKeyUnavailable)
    }

    /// D must NOT flag the "I hold an OLDER version but not the row's version" per-row miss — that device
    /// DOES hold a group key for the Click (`held` non-empty), so it is not the no-key orphan. After a
    /// rotation a removed member keeps only the dead v1; the live rows are sealed under v2 it cannot read,
    /// but `held` still carries v1 → `groupKeyUnavailable` stays FALSE.
    func test_groupKeyUnavailable_holdsOlderVersionButNotRowVersion_isNotFlagged() async throws {
        let admin = makeIdentity()
        let removed = makeIdentity()
        let staying = makeIdentity()
        let adminID = UUID(), removedID = UUID(), stayingID = UUID()
        let clickID = UUID()
        let childID = UUID()

        let api = StatefulKeyDistributionApi()
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: api))
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let plain = Data("CHILD".utf8)
        let child = try enrol(plain, vault: vault)
        api.optins[clickID] = [childID]
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
            ciphertextBase64: child.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")

        // v1 to admin + removed + staying; child opted in under v1.
        let groupKeyV1 = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKeyV1,
            members: [(adminID, admin.publicKey), (removedID, removed.publicKey), (stayingID, staying.publicKey)])
        try await service.optInPerson(personID: childID, contentKey: child.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKeyV1))

        // Rotate to v2 for admin + staying ONLY (removed is locked out), re-sealing the child under v2.
        api.currentAccountID = adminID
        let v2 = try await service.rotate(
            clickID: clickID,
            expectedVersion: 1,
            oldGroupKey: groupKeyV1,
            remainingMembers: [(adminID, admin.publicKey), (stayingID, staying.publicKey)],
            rosterContentKeys: [(childID, child.contentKey)],
            clickNameCiphertext: nil,
            memberNames: [],
            removedAccountID: removedID)
        XCTAssertEqual(v2.version, 2)

        // The removed member still HOLDS v1 (held non-empty) but the live row is v2 → decrypts nothing,
        // yet is NOT the no-key orphan: it holds a version, just not the row's. D must stay FALSE.
        api.currentAccountID = removedID
        let removedRoster = try await service.decryptRoster(clickID: clickID, identity: removed)
        XCTAssertTrue(removedRoster.roster.isEmpty, "the removed member decrypts nothing (revocation)")
        XCTAssertFalse(removedRoster.groupKeyUnavailable,
                       "holds an older version (held non-empty) → not the no-key orphan, never flagged (D)")
    }

    // MARK: - Child-key recovery (§6.3): recover an opted-in person's content key from a Click roster

    func test_recoverContentKey_returnsTheSameContentKeyTheRosterWasSealedUnder() async throws {
        let admin = makeIdentity()
        let adminID = UUID()
        let clickID = UUID()
        let childID = UUID()

        let api = StatefulKeyDistributionApi()
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        // Enrol + opt a child into the (source) Click under v1.
        let plaintext = Data("CHILD-FACE-VECTOR".utf8)
        let person = try enrol(plaintext, vault: vault)
        api.optins[clickID] = [childID]
        _ = try await api.storeEmbedding(
            personID: childID, templateIndex: 0,
            ciphertextBase64: person.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")

        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(adminID, admin.publicKey)])
        try await service.optInPerson(
            personID: childID, contentKey: person.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey))

        // Recover the child's content key from the roster — it is byte-for-byte the SAME content key
        // the embedding was sealed under (the recovery does not re-mint; "one embedding, many locks").
        api.currentAccountID = adminID
        let recovered = try await service.recoverContentKey(
            personID: childID, fromClick: clickID, identity: admin)
        XCTAssertEqual(recovered.rawBytes, person.contentKey.rawBytes)
        // And the recovered key actually opens the child's embedding ciphertext.
        XCTAssertEqual(try BlobCrypto.open(person.ciphertext, with: recovered), plaintext)
    }

    func test_recoverContentKey_personNotInRoster_failsLoud() async throws {
        let admin = makeIdentity()
        let adminID = UUID()
        let clickID = UUID()
        let absentChild = UUID()

        let api = StatefulKeyDistributionApi()
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)

        // A Click with a group key but NO opted-in child for `absentChild`.
        let groupKey = GroupKey.generate()
        _ = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(adminID, admin.publicKey)])

        api.currentAccountID = adminID
        do {
            _ = try await service.recoverContentKey(personID: absentChild, fromClick: clickID, identity: admin)
            XCTFail("recovering a content key for a person not in the roster must fail loud")
        } catch GroupKeyService.RecoveryError.contentKeyNotRecovered(let p, let c) {
            XCTAssertEqual(p, absentChild)
            XCTAssertEqual(c, clickID)
        }
    }

    func test_recoverContentKey_nonMemberHoldsNoKey_failsLoud() async throws {
        let admin = makeIdentity()
        let outsider = makeIdentity()
        let adminID = UUID(), outsiderID = UUID()
        let clickID = UUID()
        let childID = UUID()

        let api = StatefulKeyDistributionApi()
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        // A child opted in under v1, distributed ONLY to the admin (not the outsider).
        let person = try enrol(Data("CHILD".utf8), vault: vault)
        api.optins[clickID] = [childID]
        _ = try await api.storeEmbedding(
            personID: childID, templateIndex: 0,
            ciphertextBase64: person.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(adminID, admin.publicKey)])
        try await service.optInPerson(
            personID: childID, contentKey: person.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey))

        // The outsider holds no group key for this Click → cannot recover the content key (fail loud,
        // never a wrong key). Even though the roster row exists, the wrap is unopenable for them.
        api.currentAccountID = outsiderID
        do {
            _ = try await service.recoverContentKey(personID: childID, fromClick: clickID, identity: outsider)
            XCTFail("a non-member must not recover the content key")
        } catch GroupKeyService.RecoveryError.contentKeyNotRecovered {
            // expected — fail-closed
        }
    }

    // MARK: - Cross-Click opt-in round-trip (§6.3): recover from source, re-wrap under TARGET

    func test_crossClickOptIn_recoverFromSource_rewrapUnderTarget_targetMemberDecrypts() async throws {
        // The guardian is a member of BOTH the source (family) Click and the target Click. A SECOND
        // account is a member of the TARGET Click only. After the cross-Click opt-in, the target
        // member can decrypt the child — using the SAME content key, re-wrapped under the target key.
        let guardian = makeIdentity()
        let targetMember = makeIdentity()
        let guardianID = UUID(), targetMemberID = UUID()
        let sourceClickID = UUID(), targetClickID = UUID()
        let childID = UUID()

        let api = StatefulKeyDistributionApi()
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        // Enrol + opt the child into the SOURCE Click (the guardian's family Click).
        let plaintext = Data("CROSS-CLICK-CHILD".utf8)
        let person = try enrol(plaintext, vault: vault)
        _ = try await api.storeEmbedding(
            personID: childID, templateIndex: 0,
            ciphertextBase64: person.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")
        api.optins[sourceClickID] = [childID]
        let sourceKey = GroupKey.generate()
        let sourceV1 = try await service.createAndDistribute(
            clickID: sourceClickID, groupKey: sourceKey, members: [(guardianID, guardian.publicKey)])
        try await service.optInPerson(
            personID: childID, contentKey: person.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: sourceV1.versionID, key: sourceKey))

        // The TARGET Click exists with the guardian + targetMember admitted (both hold its key).
        let targetKey = GroupKey.generate()
        let targetV1 = try await service.createAndDistribute(
            clickID: targetClickID, groupKey: targetKey,
            members: [(guardianID, guardian.publicKey), (targetMemberID, targetMember.publicKey)])
        // The child is opted into the TARGET (the approved opt-in gates the roster fetch).
        api.optins[targetClickID] = [childID]

        // --- The cross-Click opt-in, as the orchestration runs it ---
        // 1. recover the content key from the SOURCE roster (the guardian holds the source key).
        api.currentAccountID = guardianID
        let recovered = try await service.recoverContentKey(
            personID: childID, fromClick: sourceClickID, identity: guardian)
        // 2. re-wrap under the TARGET Click's current group key version.
        try await service.optInPerson(
            personID: childID, contentKey: recovered,
            groupKeyVersion: GroupKeyVersionRef(versionID: targetV1.versionID, key: targetKey))

        // The TARGET member (who never held the source key) now decrypts the child via the target key.
        api.currentAccountID = targetMemberID
        let roster = try await service.decryptRoster(clickID: targetClickID, identity: targetMember).roster
        XCTAssertEqual(roster[childID], [plaintext], "the target member recovers the SAME plaintext")
    }

    // MARK: - Rotation / revocation (§6.4, §9): removed member's old key cannot decrypt the new roster

    func test_rotation_removedMemberLockedOut_remainingMemberRekeyed() async throws {
        let admin = makeIdentity()
        let staying = makeIdentity()
        let removed = makeIdentity()
        let adminID = UUID(), stayingID = UUID(), removedID = UUID()
        let clickID = UUID()
        let childID = UUID()

        let api = StatefulKeyDistributionApi()
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        // Enrol + opt in a child.
        let plaintext = Data("CHILD-V1".utf8)
        let person = try enrol(plaintext, vault: vault)
        api.optins[clickID] = [childID]
        _ = try await api.storeEmbedding(
            personID: childID, templateIndex: 0,
            ciphertextBase64: person.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")

        // v1 distributed to admin + staying + removed; child opted in under v1.
        let key1 = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: key1,
            members: [(adminID, admin.publicKey), (stayingID, staying.publicKey), (removedID, removed.publicKey)])
        try await service.optInPerson(
            personID: childID, contentKey: person.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: key1))

        // The removed member CAN decrypt under v1 (before rotation).
        api.currentAccountID = removedID
        let beforeRotation = try await service.decryptRoster(clickID: clickID, identity: removed).roster
        XCTAssertEqual(beforeRotation[childID], [plaintext])

        // --- Membership change: remove `removed`. Admin rotates to v2. ---
        // The admin (a member) recovers the roster content keys, then re-keys for the
        // REMAINING members only (admin + staying), re-wrapping content keys under v2.
        api.currentAccountID = adminID
        let v2 = try await service.rotate(
            clickID: clickID,
            expectedVersion: 1,
            oldGroupKey: key1,
            remainingMembers: [(adminID, admin.publicKey), (stayingID, staying.publicKey)],
            rosterContentKeys: [(childID, person.contentKey)],
            clickNameCiphertext: nil,
            memberNames: [],
            removedAccountID: removedID)
        XCTAssertEqual(v2.version, 2)

        // The STAYING member is re-keyed: still decrypts the child (now under v2).
        api.currentAccountID = stayingID
        let stayingRoster = try await service.decryptRoster(clickID: clickID, identity: staying).roster
        XCTAssertEqual(stayingRoster[childID], [plaintext])

        // The REMOVED member holds only the dead v1 key: it received no v2 wrap, and the
        // roster is now sealed under v2 → it can decrypt NOTHING in the new roster (§9.1).
        api.currentAccountID = removedID
        let removedRoster = try await service.decryptRoster(clickID: clickID, identity: removed)
        XCTAssertTrue(removedRoster.roster.isEmpty, "a removed member must not decrypt the post-rotation roster")
        // The removed member holds NO version of the new roster → version-not-held, the legit case,
        // NEVER flagged undecryptable (#457): revocation is fail-closed, not a corrupt-enrolment alarm.
        XCTAssertTrue(removedRoster.undecryptablePersonIDs.isEmpty,
                      "revocation (version not held) is the legit fail-closed case, never undecryptable (#457)")
    }

    // MARK: - Rotation re-seals the group-key-sealed PII under v+1 (§9.6, migration 0031)

    /// On a rotation the Click name and each member's name are decrypted under the OLD key and
    /// re-sealed under the NEW key, so a remaining member still reads them after the key moves —
    /// and the removed member (holding only the old key) cannot open the v+1 ciphertext.
    func test_rotation_reSealsClickAndMemberNames_underNewKey() async throws {
        let admin = makeIdentity()
        let staying = makeIdentity()
        let adminID = UUID(), stayingID = UUID(), removedID = UUID()
        let clickID = UUID()

        let api = StatefulKeyDistributionApi()
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: api))

        // v1 with three members; seal the Click name + the staying member's name under v1.
        let key1 = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: key1,
            members: [(adminID, admin.publicKey), (stayingID, staying.publicKey), (removedID, makeIdentity().publicKey)])
        let clickNamePlain = Data("Greenfield 3B".utf8)
        let memberNamePlain = Data("Lauren".utf8)
        let clickNameV1 = try service.sealField(clickNamePlain, underGroupKey: key1)
        let memberNameV1 = try service.sealField(memberNamePlain, underGroupKey: key1)

        // Rotate to v2 for the remaining members only, carrying the names across.
        api.currentAccountID = adminID
        let v2 = try await service.rotate(
            clickID: clickID, expectedVersion: 1, oldGroupKey: key1,
            remainingMembers: [(adminID, admin.publicKey), (stayingID, staying.publicKey)],
            rosterContentKeys: [],
            clickNameCiphertext: clickNameV1,
            memberNames: [GroupKeyService.MemberNameInput(
                accountID: stayingID, oldNameCiphertext: memberNameV1, currentVersion: 1)],
            removedAccountID: removedID)
        XCTAssertEqual(v2.version, 2)

        // The staying member recovers the NEW key and reads both names back (re-sealed under v2).
        api.currentAccountID = stayingID
        let heldV2 = try await service.fetchHeldGroupKeys(clickID: clickID, identity: staying)
        guard let newKey = heldV2[v2.versionID]?.key else { return XCTFail("staying member must hold v2") }

        let storedClickName = try XCTUnwrap(api.clickNameCiphertextBase64(clickID: clickID)
            .flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) })
        XCTAssertEqual(try service.openField(storedClickName, underGroupKey: newKey), clickNamePlain,
                       "the Click name re-seals under v2 and opens for a remaining member")

        let latest = try XCTUnwrap(api.memberNameLatest(clickID: clickID, accountID: stayingID))
        XCTAssertEqual(latest.version, 2, "the member-name version is bumped on re-seal")
        let storedMemberName = try XCTUnwrap(Data(base64Encoded: latest.ciphertext, options: .ignoreUnknownCharacters))
        XCTAssertEqual(try service.openField(storedMemberName, underGroupKey: newKey), memberNamePlain,
                       "the member name re-seals under v2 and opens for a remaining member")

        // The re-sealed names do NOT open under the OLD key (they moved to v2).
        XCTAssertThrowsError(try service.openField(storedClickName, underGroupKey: key1),
                             "the v2-sealed Click name must not open under the dead v1 key")
    }

    // MARK: - Optimistic concurrency (§6.5): a stale expected_version rotation is rejected

    func test_rotation_staleVersion_isRejected() async throws {
        let admin = makeIdentity()
        let adminID = UUID()
        let clickID = UUID()

        let api = StatefulKeyDistributionApi(currentAccountID: adminID)
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)

        // v1 in place.
        _ = try await service.createAndDistribute(
            clickID: clickID, groupKey: GroupKey.generate(),
            members: [(adminID, admin.publicKey)])

        // First rotation 1 → 2 lands.
        _ = try await service.rotate(
            clickID: clickID, expectedVersion: 1, oldGroupKey: GroupKey.generate(),
            remainingMembers: [(adminID, admin.publicKey)], rosterContentKeys: [],
            clickNameCiphertext: nil, memberNames: [], removedAccountID: nil)

        // A second admin still believing the version is 1 tries to rotate 1 → 2 again.
        // The server's optimistic-concurrency guard rejects it (the live version is 2).
        do {
            _ = try await service.rotate(
                clickID: clickID, expectedVersion: 1, oldGroupKey: GroupKey.generate(),
                remainingMembers: [(adminID, admin.publicKey)], rosterContentKeys: [],
                clickNameCiphertext: nil, memberNames: [], removedAccountID: nil)
            XCTFail("stale rotation should have been rejected")
        } catch StatefulKeyDistributionApi.RpcError.staleRotation(let expected, let current) {
            XCTAssertEqual(expected, 1)
            XCTAssertEqual(current, 2)   // the live version moved on under us
        }
    }

    // MARK: - The server never sees a usable group key or a plaintext embedding (§5.2)

    func test_serverNeverHoldsUsableKeyOrPlaintext() async throws {
        let admin = makeIdentity()
        let adminID = UUID()
        let clickID = UUID(), childID = UUID()

        let api = StatefulKeyDistributionApi(currentAccountID: adminID)
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let plaintext = Data("PLAINTEXT-CHILD-VECTOR".utf8)
        let person = try enrol(plaintext, vault: vault)
        api.optins[clickID] = [childID]
        _ = try await api.storeEmbedding(
            personID: childID, templateIndex: 0,
            ciphertextBase64: person.ciphertext.base64EncodedString(), modelVersion: "mfn-v1")

        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(adminID, admin.publicKey)])
        try await service.optInPerson(
            personID: childID, contentKey: person.contentKey,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey))

        // Reconstitute every opaque byte the roster fetch + group-key fetch would hand a
        // member (the same bytes the server holds). None equals the plaintext embedding nor
        // the raw group-key bytes.
        api.currentAccountID = adminID
        var serverHeld = Data()
        for row in try await api.fetchRosterCiphertext(clickID: clickID) {
            serverHeld.append(Data(base64Encoded: row.embeddingCiphertextBase64) ?? Data())
            serverHeld.append(Data(base64Encoded: row.wrappedContentKeyBase64) ?? Data())
        }
        for row in try await api.fetchMyGroupKeyWraps(clickID: clickID) {
            serverHeld.append(Data(base64Encoded: row.wrappedGroupKeyBase64) ?? Data())
        }
        XCTAssertNil(serverHeld.range(of: plaintext), "plaintext embedding must never cross the port")
        XCTAssertNil(serverHeld.range(of: groupKey.symmetricKey.rawBytes), "raw group key must never cross the port")
    }

    // MARK: - App-domain PII fields under the GROUP key (Click name — E2EE at rest, migration 0023)

    /// A Click name sealed under a group key opens back to the same name under that key — the crypto
    /// round-trip the Click-name encrypt-on-write / decrypt-on-read seams rely on.
    func test_sealFieldUnderGroupKey_thenOpen_roundTripsTheClickName() throws {
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: StatefulKeyDistributionApi()))
        let groupKey = GroupKey.generate()
        let name = "Greenfield 3B — 2026"   // unicode dash + digits — a real Click name

        let ciphertext = try service.sealField(Data(name.utf8), underGroupKey: groupKey)
        let opened = try service.openField(ciphertext, underGroupKey: groupKey)

        XCTAssertEqual(String(data: opened, encoding: .utf8), name)
    }

    /// The Click-name ciphertext does NOT contain the plaintext name — the server (holding only the
    /// ciphertext) cannot read "Greenfield 3B" (the server-can't-decrypt invariant, for Click names).
    func test_sealedClickName_doesNotRevealThePlaintext() throws {
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: StatefulKeyDistributionApi()))
        let groupKey = GroupKey.generate()
        let ciphertext = try service.sealField(Data("Greenfield 3B".utf8), underGroupKey: groupKey)
        XCTAssertNil(ciphertext.range(of: Data("Greenfield 3B".utf8)), "the plaintext Click name never appears in the ciphertext")
    }

    /// A WRONG group key cannot open the Click name (fail-closed on read): exactly the Click's members
    /// (who hold the group key) can read its name; a non-member — and the server — cannot.
    func test_wrongGroupKey_cannotOpenTheClickName_failClosed() throws {
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: StatefulKeyDistributionApi()))
        let right = GroupKey.generate()
        let wrong = GroupKey.generate()
        let ciphertext = try service.sealField(Data("The Smiths".utf8), underGroupKey: right)
        XCTAssertThrowsError(try service.openField(ciphertext, underGroupKey: wrong),
                             "a different group key must not open the Click name (fail-closed)")
    }

    /// A TAMPERED Click-name ciphertext fails to open rather than yielding attacker-chosen text —
    /// AES-GCM is authenticated, which is what makes the read fail-closed instead of returning junk.
    func test_tamperedClickName_failsToOpen() throws {
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: StatefulKeyDistributionApi()))
        let groupKey = GroupKey.generate()
        var ciphertext = try service.sealField(Data("Saturday football".utf8), underGroupKey: groupKey)
        ciphertext[ciphertext.count - 1] ^= 0xFF
        XCTAssertThrowsError(try service.openField(ciphertext, underGroupKey: groupKey))
    }
}
