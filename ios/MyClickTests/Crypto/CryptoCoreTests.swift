import XCTest
import CryptoKit
@testable import MyClick

/// Tests for `CryptoCore` — the owner-path composition root (PROTOCOL.md §3, §4, §10).
///
/// `CryptoCore` is the single seam the app's enrolment flow calls: it owns the identity key
/// and vault key (bootstrapping and escrowing them), seals an owned embedding, and pushes
/// the opaque result across the Storage Port. These tests drive it end-to-end on the owner
/// path with a mock family-6 API and isolated keychain accounts.
final class CryptoCoreTests: XCTestCase {

    private func makeCore(api: KeyDistributionApi) -> (CryptoCore, IdentityKeyStore, VaultKeyStore) {
        let suffix = UUID().uuidString
        let idStore = IdentityKeyStore(account: "cc.id.\(suffix)")
        let vaultStore = VaultKeyStore(account: "cc.vault.\(suffix)")
        let core = CryptoCore(
            identityKeyStore: idStore,
            vaultKeyStore: vaultStore,
            storagePort: ApiClientStoragePort(api: api))
        return (core, idStore, vaultStore)
    }

    func test_bootstrap_mintsIdentityAndVault_andYieldsPublishablePubkey() throws {
        let (core, idStore, vaultStore) = makeCore(api: MockKeyDistributionApi())
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }

        let pubkey = try core.bootstrap()
        XCTAssertFalse(pubkey.isEmpty)
        // Idempotent: a second bootstrap returns the same published key.
        XCTAssertEqual(try core.bootstrap(), pubkey)
    }

    /// The DEBUG multi-account switcher's crypto half: bootstrapping under one account's tags,
    /// then `repoint`-ing to a SECOND account's tags, yields a DIFFERENT identity public key.
    /// Each account has its own key under its own Keychain tag, so a switch genuinely swaps the
    /// principal's key material (here on the software-key path — the simulator has no Secure
    /// Enclave; on a real device each is a distinct Enclave key). The re-point is in place, so the
    /// SAME `CryptoCore` instance that `Backend.provisioner`/`enrolmentWriter` capture by reference
    /// now serves account B's key.
    func test_repoint_swapsIdentityKey_inPlace() throws {
        let suffix = UUID().uuidString
        let idA = IdentityKeyStore(account: "cc.repoint.idA.\(suffix)")
        let vaultA = VaultKeyStore(account: "cc.repoint.vaultA.\(suffix)")
        let idB = IdentityKeyStore(account: "cc.repoint.idB.\(suffix)")
        let vaultB = VaultKeyStore(account: "cc.repoint.vaultB.\(suffix)")
        defer {
            idA.deleteForTesting(); vaultA.deleteForTesting()
            idB.deleteForTesting(); vaultB.deleteForTesting()
        }

        let core = CryptoCore(
            identityKeyStore: idA,
            vaultKeyStore: vaultA,
            storagePort: ApiClientStoragePort(api: MockKeyDistributionApi()))

        let pubkeyA = try core.bootstrap()
        XCTAssertFalse(pubkeyA.isEmpty)

        // Re-point to account B's tags — returns B's identity public key, in place.
        let pubkeyB = try core.repoint(identityKeyStore: idB, vaultKeyStore: vaultB)
        XCTAssertFalse(pubkeyB.isEmpty)
        XCTAssertNotEqual(pubkeyA, pubkeyB, "Each account must have a distinct identity key")

        // The core now serves B: `ownIdentityPublicKey()` matches B's bootstrapped key, not A's.
        // `bootstrap()`/`repoint` return the X9.63 representation (`IdentityKey.publicKeyData`), so
        // compare against the same encoding.
        XCTAssertEqual(try core.ownIdentityPublicKey().x963Representation, pubkeyB)

        // Re-pointing back to A recovers A's exact key (the Keychain tag is the per-account seam).
        let pubkeyABack = try core.repoint(identityKeyStore: idA, vaultKeyStore: vaultA)
        XCTAssertEqual(pubkeyABack, pubkeyA)
    }

    func test_enrolOwnedPerson_sealsLocally_andOnlyCiphertextCrossesThePort() async throws {
        let mock = MockKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: mock)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let personID = UUID()
        let templates = (0..<6).map { Data("face vector \($0)".utf8) }
        try await core.enrolOwnedPerson(
            personID: personID, templates: templates, modelVersion: "mfn-v1")

        // One store_embedding per template, all carrying opaque ciphertext (not plaintext).
        XCTAssertEqual(mock.storedEmbeddings.count, 6)
        for (i, e) in mock.storedEmbeddings.enumerated() {
            let ct = Data(base64Encoded: e.ciphertextBase64)!
            XCTAssertNil(ct.range(of: templates[i]))
        }
        // Exactly ONE vault wrap for the person — all six templates share one content key
        // (§6.3 "each person has a single content-key that encrypts their template set").
        XCTAssertEqual(mock.contentKeyWraps.count, 1)
        XCTAssertEqual(mock.contentKeyWraps.first?.wraps.map(\.wrappedUnder), [.vaultKey])
    }

    /// E2EE-at-rest age band (migration 0025): `sealEnrolment` seals the age band under the SAME
    /// content key as the name and templates, so it round-trips under that one key, the ciphertext
    /// hides the plaintext label, and a foreign content key fails closed (AES-GCM is authenticated).
    /// This is the age-band analogue of the name seal — one content key locks the face, the name,
    /// and the age band; exactly the recognising audience reads all three, the server none.
    func test_sealEnrolment_sealsAgeBand_underTheSameContentKey_roundTripsAndFailsClosed() async throws {
        let (core, idStore, vaultStore) = makeCore(api: MockKeyDistributionApi())
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let templates = (0..<3).map { Data("vec \($0)".utf8) }
        let sealed = try core.sealEnrolment(templates: templates, displayName: "Mia", ageBand: .child)

        // The age-band ciphertext is non-empty and does NOT contain the plaintext label.
        XCTAssertFalse(sealed.ageBandCiphertext.isEmpty)
        XCTAssertNil(sealed.ageBandCiphertext.range(of: Data("child".utf8)),
                     "the plaintext age-band label never appears in the ciphertext")

        // It decrypts back to the label under the SAME content key that opens the name + templates —
        // recover that content key from the single vault wrap (one content key, many locks).
        let vault = try core.vaultCrypto()
        let contentKey = try vault.unwrapContentKeyFromVault(sealed.wrappedContentKey)
        let ageLabel = String(data: try vault.openField(sealed.ageBandCiphertext, with: contentKey), encoding: .utf8)
        XCTAssertEqual(ageLabel, AgeBand.child.rawValue, "the sealed age band decrypts back under the person's content key")
        // The name opens under the very same content key — proving they share it.
        let name = String(data: try vault.openField(sealed.displayNameCiphertext, with: contentKey), encoding: .utf8)
        XCTAssertEqual(name, "Mia")

        // FAIL-CLOSED: a foreign content key cannot open the age band (server can't decrypt).
        let foreign = try vault.newPersonContentKey()
        XCTAssertThrowsError(try vault.openField(sealed.ageBandCiphertext, with: foreign),
                             "a wrong content key must fail to open the age band (fail-closed)")
    }

    /// `openOwnedAgeBand` fail-closed paths (migration 0025): a nil/empty ciphertext (an unconverted
    /// legacy row) returns nil so the caller falls back to the owner-gated legacy enum; an account
    /// that cannot recover the person's content key (not in the roster) also returns nil — never a
    /// throw that would blank the whole list, and never a plaintext leak.
    func test_openOwnedAgeBand_nilCiphertext_andUnrecoverablePerson_failClosed() async throws {
        let (core, idStore, vaultStore) = makeCore(api: MockKeyDistributionApi())
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        // nil ciphertext → nil (legacy row; caller uses the legacy enum).
        let legacy = try await core.openOwnedAgeBand(nil, forOwnedPerson: UUID(), inClick: UUID())
        XCTAssertNil(legacy)

        // A real-looking ciphertext for a person NOT in any roster the account holds → fail-closed nil
        // (the content key cannot be recovered), not a throw.
        let unrecoverable = try await core.openOwnedAgeBand(Data("not-mine".utf8), forOwnedPerson: UUID(), inClick: UUID())
        XCTAssertNil(unrecoverable)
    }

    /// The guardian opt-in seam (the §6.3 NOTE in `enrolOwnedPerson`): after enrolling an
    /// owned person under the vault, `optInOwnedPerson` adds the `.group` wrap of the SAME
    /// content key (recovered from the vault wrap, never re-minted), and a Click MEMBER then
    /// decrypts that person's exact plaintext template through the group key (§6.3, §7.3).
    func test_optInOwnedPerson_memberDecryptsThroughGroupKey() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        // The owner (guardian) enrols a child under the vault.
        let childID = UUID()
        let templates = [Data("CHILD-TEMPLATE-0".utf8), Data("CHILD-TEMPLATE-1".utf8)]
        try await core.enrolOwnedPerson(personID: childID, templates: templates, modelVersion: "mfn-v1")

        // The owner's vault wrap for the child — what `optInOwnedPerson` recovers the
        // content key from (the same wrap the server stored).
        let vaultWrap = try await firstVaultWrap(api: api, personID: childID)

        // Admin distributes a group key v1 to a member; the member will read the roster.
        let memberIdentity = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        let memberID = UUID()
        let clickID = UUID()
        let groupKey = GroupKey.generate()
        let v1 = try await core.groupKeyService().createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(memberID, memberIdentity.publicKey)])
        api.optins[clickID] = [childID]

        // The owner opts the child into the Click — adds the `.group` wrap of the SAME key.
        try await core.optInOwnedPerson(
            personID: childID,
            vaultWrappedContentKey: vaultWrap,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version))

        // The member decrypts the roster → recovers the child's exact plaintext templates.
        api.currentAccountID = memberID
        let roster = try await core.groupKeyService().decryptRoster(clickID: clickID, identity: memberIdentity).roster
        XCTAssertEqual(roster[childID], templates)
    }

    /// Fetch the person's stored vault wrap back from the stateful API (the owner-private
    /// wrap), mirroring "the owner can fetch back their own person's vault wrap".
    private func firstVaultWrap(api: StatefulKeyDistributionApi, personID: UUID) async throws -> Data {
        // The stateful double records the vault wrap on putContentKeyWraps; expose it via a
        // group-less fetch is not part of family-6, so read it through the recorded state.
        let wrap = try XCTUnwrap(api.vaultWrapBase64(personID: personID))
        return try XCTUnwrap(Data(base64Encoded: wrap))
    }

    // MARK: - FIX A: vault-first content-key recovery for the name/age-band re-seal (issue #337)

    /// THE BUG (issue #337). The name/age-band backfill re-seals a person's name under their content
    /// key, recovered for years ONLY via the home (family) Click's `.group` wrap. When the account's
    /// home Click is the STALE / DUPLICATE one that holds NO `.group` wrap for the person (the person's
    /// group wrap lives under the OTHER family Click), the old group-key-only recovery threw
    /// `contentKeyNotRecovered`, the re-seal threw, and the name was never sealed — "name not set yet"
    /// forever.
    ///
    /// THE FIX. `sealDisplayName` now recovers the content key VAULT-FIRST: an owned person always has a
    /// `vault_key` content-key wrap (written at enrolment), and the account's vault key always opens it —
    /// home-Click-INDEPENDENT. So even when the passed home Click holds no group wrap, the name re-seals,
    /// under the IDENTICAL content key (it round-trips back under the vault wrap's content key).
    func test_sealDisplayName_recoversViaVaultWrap_whenHomeClickHasNoGroupWrap() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        // Enrol an owned person under the vault ONLY — this writes the `vault_key` wrap and the
        // embeddings, but NO `.group` wrap (the person is not opted into any Click). This is exactly the
        // dup-family situation: the home Click the backfill passes holds no group wrap for this person.
        let personID = UUID()
        let templates = [Data("FACE-0".utf8), Data("FACE-1".utf8)]
        try await core.enrolOwnedPerson(personID: personID, templates: templates, modelVersion: "mfn-v1")

        // The stale/duplicate home family Click — it exists, but holds NO `.group` wrap for this person.
        let staleHomeClickID = UUID()

        // The OLD path (group-key recovery against this home Click) would throw; the vault-first path
        // succeeds and seals the name.
        let nameCiphertext = try await core.sealDisplayName("Lauren", forOwnedPerson: personID, inClick: staleHomeClickID)
        XCTAssertFalse(nameCiphertext.isEmpty)
        XCTAssertNil(nameCiphertext.range(of: Data("Lauren".utf8)),
                     "the plaintext name never appears in the ciphertext")

        // The sealed name decrypts back under the content key recovered from the VAULT wrap — proving
        // it was sealed under the person's existing content key, never a re-minted one.
        let vaultWrap = try await firstVaultWrap(api: api, personID: personID)
        let contentKey = try core.vaultCrypto().unwrapContentKeyFromVault(vaultWrap)
        let opened = String(data: try core.vaultCrypto().openField(nameCiphertext, with: contentKey), encoding: .utf8)
        XCTAssertEqual(opened, "Lauren", "the name re-seals under the person's existing (vault-recovered) content key")
    }

    /// The age-band sibling shares the same vault-first recovery helper: `sealAgeBand` also seals via the
    /// vault wrap when the home Click holds no group wrap (the exact mirror of the name test above).
    func test_sealAgeBand_recoversViaVaultWrap_whenHomeClickHasNoGroupWrap() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let personID = UUID()
        try await core.enrolOwnedPerson(personID: personID, templates: [Data("FACE".utf8)], modelVersion: "mfn-v1")
        let staleHomeClickID = UUID()

        let ageCiphertext = try await core.sealAgeBand(.child, forOwnedPerson: personID, inClick: staleHomeClickID)
        let vaultWrap = try await firstVaultWrap(api: api, personID: personID)
        let contentKey = try core.vaultCrypto().unwrapContentKeyFromVault(vaultWrap)
        let label = String(data: try core.vaultCrypto().openField(ageCiphertext, with: contentKey), encoding: .utf8)
        XCTAssertEqual(label, AgeBand.child.rawValue, "the age band re-seals under the vault-recovered content key")
    }

    /// FALLBACK, not a replacement: when the vault wrap is somehow ABSENT (an old row that predates the
    /// vault wrap, or a foreign person the read returns nil for), `sealDisplayName` falls back to the
    /// pre-existing home-Click GROUP-KEY recovery — so the seam is strictly MORE robust than before, and
    /// the normal opted-in person still re-seals via the group key. Here the person IS opted into the
    /// home Click (a real `.group` wrap), but the vault wrap is cleared — proving the group path is still
    /// reached and recovers the identical content key.
    func test_sealDisplayName_fallsBackToGroupKey_whenVaultWrapAbsent() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        // Enrol the person, then opt them into a home Click THIS account is a member of (so a `.group`
        // wrap + a held group key exist for the recovery). The account wraps the group key for ITSELF —
        // its OWN identity public key — so the core's own held key can later unwrap the roster (the
        // recovery path the seal uses internally).
        let personID = UUID()
        let templates = [Data("FACE-0".utf8)]
        try await core.enrolOwnedPerson(personID: personID, templates: templates, modelVersion: "mfn-v1")
        let vaultWrapData = try await firstVaultWrap(api: api, personID: personID)

        // Capture the content key the vault wrap holds NOW (before clearing it) — it is the single
        // content key for this person, identical no matter which path recovers it ("one embedding, many
        // locks"). The post-hoc assertion opens the name under it.
        let contentKey = try core.vaultCrypto().unwrapContentKeyFromVault(vaultWrapData)

        let selfIdentityPub = try core.ownIdentityPublicKey()
        let selfAccountID = UUID()
        api.currentAccountID = selfAccountID   // the stateful double reads the roster as this member
        let homeClickID = UUID()
        let groupKey = GroupKey.generate()
        let v1 = try await core.groupKeyService().createAndDistribute(
            clickID: homeClickID, groupKey: groupKey, members: [(selfAccountID, selfIdentityPub)])
        api.optins[homeClickID] = [personID]
        try await core.optInOwnedPerson(
            personID: personID,
            vaultWrappedContentKey: vaultWrapData,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version))

        // Now SIMULATE the vault wrap being absent — the recovery must fall through to the GROUP path
        // (the core's own held key unwraps the home-Click roster, recovering the same content key).
        api.clearVaultWrap(personID: personID)

        let nameCiphertext = try await core.sealDisplayName("Mia", forOwnedPerson: personID, inClick: homeClickID)
        XCTAssertFalse(nameCiphertext.isEmpty)
        // It decrypts under the person's single content key — proving the group-key fallback recovered
        // the same key the vault wrap held and sealed the name under it.
        let opened = String(data: try core.vaultCrypto().openField(nameCiphertext, with: contentKey), encoding: .utf8)
        XCTAssertEqual(opened, "Mia", "the name re-seals via the group-key fallback when the vault wrap is gone")
    }

    /// Both paths fail (no vault wrap AND not in any held Click roster) → the re-seal aborts loudly with
    /// `contentKeyNotRecovered`, NEVER a plaintext fallback (spec §5.6). This is the genuine "no key
    /// anywhere" case, and it must still throw.
    func test_sealDisplayName_throwsWhenNeitherPathRecovers() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        // A person that was never enrolled here (no vault wrap) and is in no roster (no group wrap).
        let unknownPerson = UUID()
        do {
            _ = try await core.sealDisplayName("Nobody", forOwnedPerson: unknownPerson, inClick: UUID())
            XCTFail("expected contentKeyNotRecovered when neither the vault nor the group path recovers")
        } catch let error as GroupKeyService.RecoveryError {
            guard case .contentKeyNotRecovered = error else {
                return XCTFail("unexpected RecoveryError case: \(error)")
            }
            // Correct: fail loud, no plaintext fallback.
        }
    }

    // MARK: - #496: strict vault-only recovery + write-time self-check + has-server-embeddings probe

    /// `recoverOwnedContentKeyVaultFirstStrict` returns the canonical content key when a vault wrap exists
    /// and opens — the already-enrolled REUSE case (#496 R-RE3). The key it returns is the IDENTICAL content
    /// key the vault wrap holds (never re-minted).
    func test_strictRecovery_returnsKey_whenVaultWrapOpens() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let personID = UUID()
        try await core.enrolOwnedPerson(personID: personID, templates: [Data("FACE".utf8)], modelVersion: "mfn-v1")
        let recovered = try await core.recoverOwnedContentKeyVaultFirstStrict(personID: personID)
        let expected = try core.vaultCrypto().unwrapContentKeyFromVault(
            try await firstVaultWrap(api: api, personID: personID))
        XCTAssertNotNil(recovered)
        XCTAssertEqual(recovered, expected, "strict recovery returns the canonical (vault-held) content key")
    }

    /// A genuinely ABSENT vault wrap returns `nil` (the mint-vs-abort fork) — NOT a throw — and crucially
    /// does NOT consult the group-key path even when a home-Click group wrap could recover a key (#496 R-RE3:
    /// no group fallback on the strict write path).
    func test_strictRecovery_returnsNil_whenVaultWrapAbsent_noGroupFallback() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        // Enrol + opt into a home Click this account holds the key for (a real group wrap exists), then drop
        // the vault wrap. The LENIENT recovery would group-fallback; the STRICT one must NOT — it returns nil.
        let personID = UUID()
        try await core.enrolOwnedPerson(personID: personID, templates: [Data("FACE".utf8)], modelVersion: "mfn-v1")
        let vaultWrap = try await firstVaultWrap(api: api, personID: personID)
        let selfAccountID = UUID()
        api.currentAccountID = selfAccountID
        let homeClickID = UUID()
        let groupKey = GroupKey.generate()
        let v1 = try await core.groupKeyService().createAndDistribute(
            clickID: homeClickID, groupKey: groupKey, members: [(selfAccountID, try core.ownIdentityPublicKey())])
        api.optins[homeClickID] = [personID]
        try await core.optInOwnedPerson(
            personID: personID, vaultWrappedContentKey: vaultWrap,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version))
        api.clearVaultWrap(personID: personID)

        let recovered = try await core.recoverOwnedContentKeyVaultFirstStrict(personID: personID)
        XCTAssertNil(recovered, "strict recovery returns nil for an absent vault wrap — NO group fallback (R-RE3)")
    }

    /// A vault wrap PRESENT but corrupt (won't open) THROWS `ContentKeyUnrecoverableError` — a hard fault,
    /// never a fall-through (#496 R-RE3).
    func test_strictRecovery_throws_whenVaultWrapWontOpen() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let personID = UUID()
        try await core.enrolOwnedPerson(personID: personID, templates: [Data("FACE".utf8)], modelVersion: "mfn-v1")
        api.seedCorruptVaultWrap(personID: personID, garbageBase64: Data("garbage".utf8).base64EncodedString())
        do {
            _ = try await core.recoverOwnedContentKeyVaultFirstStrict(personID: personID)
            XCTFail("expected ContentKeyUnrecoverableError for a present-but-won't-open vault wrap")
        } catch let error as CryptoCore.ContentKeyUnrecoverableError {
            XCTAssertEqual(error.personID, personID)
        }
    }

    /// The write-time self-check (#496 part D): the RECOVERED key opens ≥1 of the person's embeddings → true;
    /// a WRONG key opens none → false (the abort signal). Drives the writer's `ContentKeyDoesNotOpenError`.
    func test_selfCheck_trueForRightKey_falseForWrong() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        // Enrol + opt into a home Click this account holds, so `fetchRosterCiphertext` returns the embeddings.
        let personID = UUID()
        try await core.enrolOwnedPerson(personID: personID, templates: [Data("FACE-0".utf8), Data("FACE-1".utf8)], modelVersion: "mfn-v1")
        let vaultWrap = try await firstVaultWrap(api: api, personID: personID)
        let selfAccountID = UUID()
        api.currentAccountID = selfAccountID
        let homeClickID = UUID()
        let groupKey = GroupKey.generate()
        let v1 = try await core.groupKeyService().createAndDistribute(
            clickID: homeClickID, groupKey: groupKey, members: [(selfAccountID, try core.ownIdentityPublicKey())])
        api.optins[homeClickID] = [personID]
        try await core.optInOwnedPerson(
            personID: personID, vaultWrappedContentKey: vaultWrap,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version))

        let rightKey = try core.vaultCrypto().unwrapContentKeyFromVault(vaultWrap)
        let opensRight = try await core.verifyContentKeyOpensExistingEmbedding(
            personID: personID, inClick: homeClickID, contentKey: rightKey)
        XCTAssertTrue(opensRight, "the canonical content key opens the person's embeddings")

        let wrongKey = SymmetricKey(size: .bits256)
        let opensWrong = try await core.verifyContentKeyOpensExistingEmbedding(
            personID: personID, inClick: homeClickID, contentKey: wrongKey)
        XCTAssertFalse(opensWrong, "a wrong content key opens none of the embeddings (the abort signal)")
    }

    /// The has-server-embeddings probe (#496 part A): true once the person is opted into a Click this
    /// account holds the key for (embeddings on the wire); false for a never-seen person.
    func test_hasServerEmbeddings_trueAfterOptIn_falseForUnknown() async throws {
        let api = StatefulKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let personID = UUID()
        try await core.enrolOwnedPerson(personID: personID, templates: [Data("FACE".utf8)], modelVersion: "mfn-v1")
        let vaultWrap = try await firstVaultWrap(api: api, personID: personID)
        let selfAccountID = UUID()
        api.currentAccountID = selfAccountID
        let homeClickID = UUID()
        let groupKey = GroupKey.generate()
        let v1 = try await core.groupKeyService().createAndDistribute(
            clickID: homeClickID, groupKey: groupKey, members: [(selfAccountID, try core.ownIdentityPublicKey())])
        api.optins[homeClickID] = [personID]
        try await core.optInOwnedPerson(
            personID: personID, vaultWrappedContentKey: vaultWrap,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version))

        let hasIt = try await core.hasServerEmbeddings(personID: personID, inClick: homeClickID)
        XCTAssertTrue(hasIt, "an opted-in person has server embeddings")
        let unknown = try await core.hasServerEmbeddings(personID: UUID(), inClick: homeClickID)
        XCTAssertFalse(unknown, "a never-seen person has no server embeddings")
    }

    /// The owner can read their whole template set back through the single vault wrap.
    func test_ownerCanDecryptWholeSet_throughTheVault() async throws {
        let mock = MockKeyDistributionApi()
        let (core, idStore, vaultStore) = makeCore(api: mock)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let personID = UUID()
        let templates = (0..<6).map { slot in
            Data((0..<2048).map { byte in UInt8((byte &+ slot) & 0x7F) })
        }
        try await core.enrolOwnedPerson(personID: personID, templates: templates, modelVersion: "mfn-v1")

        let vault = try core.vaultCrypto()
        let wrap = Data(base64Encoded: mock.contentKeyWraps.first!.wraps.first!.wrappedContentKeyBase64)!
        let contentKey = try vault.unwrapContentKeyFromVault(wrap)
        for (i, e) in mock.storedEmbeddings.enumerated() {
            let ct = Data(base64Encoded: e.ciphertextBase64)!
            XCTAssertEqual(try vault.decryptTemplate(ct, with: contentKey), templates[i])
        }
    }
}
