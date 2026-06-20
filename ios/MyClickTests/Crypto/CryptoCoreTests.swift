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
        let roster = try await core.groupKeyService().decryptRoster(clickID: clickID, identity: memberIdentity)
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
