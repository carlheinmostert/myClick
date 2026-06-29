import XCTest
import CryptoKit
@testable import MyClick

/// Tests for ADR-0019 Option B — group-key vault escrow + recover/re-wrap (`GroupKeyDurabilityService`).
///
/// These drive the durability payoff end-to-end through the **stateful** family-6 double: the admin
/// escrows a Click's group key under the vault key (BACKUP), then an identity-key swap (reinstall /
/// sign-out → fresh identity key) orphans every `group_key_wrap`, then RECOVERY unseals the escrowed
/// key with the iCloud-escrowed vault key and re-wraps it under the fresh identity key so the roster
/// decrypts again.
///
/// **Why no Keychain.** Identity-key loss is modelled at the key level — two distinct software
/// `IdentityKey`s, `oldIdentity` (used to distribute) and `newIdentity` (the fresh one after loss) —
/// exactly as `GroupKeyServiceTests` uses software identity keys (the SE path is device-only). The
/// vault key, by contrast, is the SAME `VaultKey` across the swap (it IS escrowed to iCloud, so it
/// survives the reinstall) — that asymmetry is the whole point of Option B.
final class GroupKeyDurabilityServiceTests: XCTestCase {

    // Software identity keys (the SE path is device-only; the sim uses the software fallback).
    private func makeIdentity() -> IdentityKey {
        IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
    }

    /// A person enrolled by a guardian: one content key + one embedding, already sealed owner-side.
    private func enrol(_ embedding: Data, vault: VaultCryptoService) throws -> (contentKey: SymmetricKey, ciphertext: Data) {
        let ck = try vault.newPersonContentKey()
        let ct = try vault.encryptTemplate(embedding, with: ck)
        return (ck, ct)
    }

    // MARK: - Vault seal/open round-trip (the primitive Option B reuses)

    func test_vaultSealOpen_roundTrips_andTamperedThrows() throws {
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())
        let groupKey = GroupKey.generate()

        // Seal the group key under the vault key, then open it → byte-for-byte the same key.
        let sealed = try vault.wrapContentKeyUnderVault(groupKey.symmetricKey)
        let opened = try vault.unwrapContentKeyFromVault(sealed)
        XCTAssertEqual(GroupKey(opened), groupKey)

        // A tampered ciphertext THROWS (AES-GCM is authenticated — never attacker-chosen plaintext).
        var tampered = sealed
        tampered[tampered.count - 1] ^= 0xFF
        XCTAssertThrowsError(try vault.unwrapContentKeyFromVault(tampered))
    }

    // MARK: - Backup + recovery round-trip (the durability payoff)

    /// The headline test: escrow → identity-key loss makes the roster undecryptable
    /// (`groupKeyUnavailable == true`) → recover + re-wrap → the roster decrypts again under the FRESH
    /// identity key.
    func test_backupThenIdentityLossThenRecover_rosterDecryptsAgain() async throws {
        let oldIdentity = makeIdentity()
        let newIdentity = makeIdentity()
        let accountID = UUID()
        let clickID = UUID()
        // The vault key SURVIVES the reinstall (it is iCloud-escrowed) — the same key on both sides.
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let durability = GroupKeyDurabilityService(storagePort: port, vaultCrypto: vault)

        // 1. Admin (self) creates the Click's group key v1 under the OLD identity key and escrows it.
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(accountID, oldIdentity.publicKey)])
        XCTAssertNotNil(v1.newGroupKey, "createAndDistribute threads the established key out for escrow")
        await durability.backUpGroupKey(groupKey, versionID: v1.versionID, clickID: clickID)
        XCTAssertNotNil(api.groupKeyVaultWrapBase64(versionID: v1.versionID, accountID: accountID),
                        "backup escrowed the group key under the vault key")

        // 2. A child is opted into the Click (a roster row exists), so the orphan signature is visible.
        let (childCK, childCT) = try enrol(Data("child face".utf8), vault: vault)
        let childID = UUID()
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
                                         ciphertextBase64: childCT.base64EncodedString(), modelVersion: "mfn-v1")
        api.optins[clickID] = [childID]
        try await service.optInPerson(
            personID: childID, contentKey: childCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version))

        // Sanity: BEFORE the swap, the roster decrypts the child under the OLD identity.
        let before = try await service.decryptRoster(clickID: clickID, identity: oldIdentity)
        XCTAssertEqual(before.roster[childID]?.count, 1)
        XCTAssertFalse(before.groupKeyUnavailable)

        // 3. IDENTITY-KEY LOSS: a fresh identity key (reinstall / sign-out). The old group_key_wrap is
        //    sealed to the OLD identity key, so the NEW identity unwraps nothing → groupKeyUnavailable.
        let orphaned = try await service.decryptRoster(clickID: clickID, identity: newIdentity)
        XCTAssertTrue(orphaned.groupKeyUnavailable,
                      "before recovery: the device holds NO group key for the Click (Option D signature)")
        XCTAssertTrue(orphaned.roster.isEmpty, "before recovery: the orphaned roster decrypts nothing")

        // 4. RECOVERY: unseal the escrowed group key with the (surviving) vault key, re-wrap it under
        //    the FRESH identity key, re-distribute to self. The account must publish the new key so the
        //    admin path can wrap for it — but recovery wraps for SELF using the passed pubkey directly.
        let recovered = await durability.recoverAndReWrap(
            clickID: clickID, accountID: accountID, identityPublicKey: newIdentity.publicKey)
        XCTAssertEqual(recovered, 1, "exactly one version (v1) recovered + re-wrapped")

        // 5. AFTER recovery: the roster decrypts the child again under the FRESH identity key.
        let after = try await service.decryptRoster(clickID: clickID, identity: newIdentity)
        XCTAssertFalse(after.groupKeyUnavailable, "after recovery: the device holds the group key again")
        XCTAssertEqual(after.roster[childID]?.count, 1, "after recovery: the child is recognisable again")
    }

    // MARK: - Backup is best-effort: a failing put never throws

    func test_backup_isBestEffort_neverThrows_onPutFailure() async throws {
        // A port whose putGroupKeyVaultWrap always throws — backup must swallow it (logged), never throw.
        let port = ThrowingPutVaultWrapPort()
        let durability = GroupKeyDurabilityService(
            storagePort: port, vaultCrypto: VaultCryptoService(vaultKey: VaultKey.generate()))
        // No `try` — the API is non-throwing by contract (best-effort). Reaching the next line is the
        // assertion: a throw would fail the test by propagating.
        await durability.backUpGroupKey(GroupKey.generate(), versionID: UUID(), clickID: UUID())
        XCTAssertTrue(port.putAttempted, "backup attempted the escrow write")
    }

    // MARK: - Rotation: the NEW (live) version is escrowed and recovery re-wraps the LATEST

    /// After a rotation, recovery must re-wrap the LATEST version (the one the roster is sealed under),
    /// not a stale one. This drives `CryptoCore.rotateGroupKey`'s escrow-on-rotation: the new key is
    /// threaded out of `GroupKeyService.rotate`, escrowed, and recovery picks it up.
    func test_rotation_escrowsNewVersion_andRecoveryReWrapsLatest() async throws {
        let oldIdentity = makeIdentity()
        let newIdentity = makeIdentity()
        let accountID = UUID()
        let clickID = UUID()
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let durability = GroupKeyDurabilityService(storagePort: port, vaultCrypto: vault)

        // v1: create + escrow.
        let groupKey1 = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey1, members: [(accountID, oldIdentity.publicKey)])
        await durability.backUpGroupKey(groupKey1, versionID: v1.versionID, clickID: clickID)

        // A child opted in under v1, with the content key carried over on rotation.
        let (childCK, childCT) = try enrol(Data("child face".utf8), vault: vault)
        let childID = UUID()
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
                                         ciphertextBase64: childCT.base64EncodedString(), modelVersion: "mfn-v1")
        api.optins[clickID] = [childID]
        try await service.optInPerson(
            personID: childID, contentKey: childCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey1, version: v1.version))

        // ROTATE to v2 (self remains the sole member; the roster content key is carried over). The new
        // key is threaded out, and we escrow it — exactly what CryptoCore.rotateGroupKey does at site 3.
        let v2 = try await service.rotate(
            clickID: clickID,
            expectedVersion: v1.version,
            oldGroupKey: groupKey1,
            remainingMembers: [(accountID, oldIdentity.publicKey)],
            rosterContentKeys: [(personID: childID, contentKey: childCK)],
            clickNameCiphertext: nil,
            memberNames: [],
            removedAccountID: nil)
        XCTAssertEqual(v2.version, 2)
        let newKey2 = try XCTUnwrap(v2.newGroupKey, "rotate threads the new key out for escrow")
        await durability.backUpGroupKey(newKey2, versionID: v2.versionID, clickID: clickID)

        // The v2 escrow exists (the LATEST version is durable).
        XCTAssertNotNil(api.groupKeyVaultWrapBase64(versionID: v2.versionID, accountID: accountID))

        // IDENTITY-KEY LOSS, then RECOVERY: both versions are escrowed → both re-wrapped.
        let recovered = await durability.recoverAndReWrap(
            clickID: clickID, accountID: accountID, identityPublicKey: newIdentity.publicKey)
        XCTAssertEqual(recovered, 2, "both v1 and v2 escrows recovered (rotation history)")

        // The roster decrypts under the fresh identity, using the LATEST version (v2) the child's
        // content key was carried over to.
        let after = try await service.decryptRoster(clickID: clickID, identity: newIdentity)
        XCTAssertFalse(after.groupKeyUnavailable)
        XCTAssertEqual(after.roster[childID]?.count, 1,
                       "after recovery the child decrypts under the re-wrapped LATEST version")
    }

    // MARK: - Validate-before-overwrite: a DIVERGENT escrow must NOT clobber a working wrap (#502)

    /// THE issue-#502 regression. The escrow row holds bytes that unseal CLEANLY under the vault key but
    /// to a group key that is NOT the one the Click's content was sealed under (a "divergent escrow" —
    /// field-proven on iPhone A: held v1, 10 rows on the wire, 0 decrypted). Before the fix,
    /// `recoverAndReWrap` re-wrapped that divergent key under the fresh identity and UPSERT-overwrote the
    /// account's working self-wrap, so the device then "held" a v1 key that decrypted NOTHING — its
    /// people silently vanished from recognition. The fix VALIDATES the unsealed key against a roster
    /// content wrap (authenticated AES-GCM) before the overwrite and SKIPS a version that does not open.
    ///
    /// This test installs a WORKING v1 wrap for the fresh identity (the roster decrypts), then escrows a
    /// DIVERGENT key, then runs recovery, and asserts: (a) recovery reports 0 versions recovered (the
    /// divergent version was skipped), and (b) the roster STILL decrypts via the original good wrap — the
    /// working wrap was never clobbered.
    func test_divergentEscrow_doesNotOverwriteWorkingWrap_rosterStillDecrypts() async throws {
        let freshIdentity = makeIdentity()
        let accountID = UUID()
        let clickID = UUID()
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let durability = GroupKeyDurabilityService(storagePort: port, vaultCrypto: vault)

        // 1. Establish v1 with the CORRECT group key, distributed to the fresh identity (so this device
        //    already HOLDS a working wrap — the "installed working wrap" the bug would clobber).
        let correctKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: correctKey, members: [(accountID, freshIdentity.publicKey)])

        // 2. Opt a child in under the CORRECT key (so the roster has a content wrap to witness, and the
        //    roster genuinely decrypts under the good wrap).
        let (childCK, childCT) = try enrol(Data("child face".utf8), vault: vault)
        let childID = UUID()
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
                                         ciphertextBase64: childCT.base64EncodedString(), modelVersion: "mfn-v1")
        api.optins[clickID] = [childID]
        try await service.optInPerson(
            personID: childID, contentKey: childCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: correctKey, version: v1.version))

        // Sanity: BEFORE recovery the roster decrypts the child under the good wrap.
        let before = try await service.decryptRoster(clickID: clickID, identity: freshIdentity)
        XCTAssertEqual(before.roster[childID]?.count, 1, "pre-recovery: the good wrap decrypts the roster")
        XCTAssertFalse(before.groupKeyUnavailable)

        // 3. Escrow a DIVERGENT key for v1 — a DIFFERENT random group key sealed under the vault key.
        //    This is the corrupt-escrow shape: it unseals cleanly (the vault key is correct) but to the
        //    WRONG group key. `putGroupKeyVaultWrap` writes for `currentAccountID` (= accountID).
        let divergentKey = GroupKey.generate()
        XCTAssertNotEqual(divergentKey, correctKey, "the escrow must hold a different key than the content")
        let divergentEscrow = try vault.wrapContentKeyUnderVault(divergentKey.symmetricKey)
        try await port.putGroupKeyVaultWrap(groupKeyVersionID: v1.versionID, wrappedGroupKey: divergentEscrow)
        XCTAssertNotNil(api.groupKeyVaultWrapBase64(versionID: v1.versionID, accountID: accountID),
                        "setup: the divergent escrow row is present")

        // 4. RECOVERY runs. With the fix, the unsealed divergent key fails to open the roster's v1
        //    content wrap, so the version is SKIPPED — nothing recovered, no overwrite.
        let recovered = await durability.recoverAndReWrap(
            clickID: clickID, accountID: accountID, identityPublicKey: freshIdentity.publicKey)
        XCTAssertEqual(recovered, 0,
                       "the divergent escrow must NOT be installed — validate-before-overwrite skips it (#502)")

        // 5. PAYOFF: the roster STILL decrypts the child — the working wrap was never clobbered.
        let after = try await service.decryptRoster(clickID: clickID, identity: freshIdentity)
        XCTAssertFalse(after.groupKeyUnavailable,
                       "after the skipped recovery the device still holds a WORKING group key for the Click")
        XCTAssertEqual(after.roster[childID]?.count, 1,
                       "the child is STILL recognisable — the divergent escrow did not silently break recognition (#502)")
    }

    /// The validate-before-overwrite guard must NOT block the genuine wipe-recovery case: held key lost
    /// AND the escrow holds the CORRECT key. This is the happy path the existing
    /// `test_backupThenIdentityLossThenRecover_rosterDecryptsAgain` covers; this companion asserts the
    /// SAME outcome holds specifically against the new validation — a correct escrow validates and
    /// recovers, proving the guard discriminates divergent escrows from correct ones.
    func test_correctEscrow_afterWipe_stillValidatesAndRecovers() async throws {
        let oldIdentity = makeIdentity()
        let newIdentity = makeIdentity()
        let accountID = UUID()
        let clickID = UUID()
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let durability = GroupKeyDurabilityService(storagePort: port, vaultCrypto: vault)

        // v1 under the OLD identity, CORRECT escrow, a child opted in.
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(accountID, oldIdentity.publicKey)])
        await durability.backUpGroupKey(groupKey, versionID: v1.versionID, clickID: clickID)
        let (childCK, childCT) = try enrol(Data("child face".utf8), vault: vault)
        let childID = UUID()
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
                                         ciphertextBase64: childCT.base64EncodedString(), modelVersion: "mfn-v1")
        api.optins[clickID] = [childID]
        try await service.optInPerson(
            personID: childID, contentKey: childCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version))

        // WIPE: the fresh identity holds nothing → orphaned.
        let orphaned = try await service.decryptRoster(clickID: clickID, identity: newIdentity)
        XCTAssertTrue(orphaned.groupKeyUnavailable, "pre-recovery: orphaned by the identity-key swap")

        // RECOVERY: the CORRECT escrow validates against the v1 content wrap → re-wrapped + installed.
        let recovered = await durability.recoverAndReWrap(
            clickID: clickID, accountID: accountID, identityPublicKey: newIdentity.publicKey)
        XCTAssertEqual(recovered, 1, "a correct escrow validates and recovers (the guard does not block it)")

        let after = try await service.decryptRoster(clickID: clickID, identity: newIdentity)
        XCTAssertFalse(after.groupKeyUnavailable, "after recovery the device holds the correct group key again")
        XCTAssertEqual(after.roster[childID]?.count, 1, "the child is recognisable again — wipe-recovery intact")
    }

    /// A correct escrow for a Click with NO opted-in roster yet (no content wrap to witness) must still
    /// recover — the no-witness case is treated as validated so Option B's genuine wipe-recovery isn't
    /// defeated when the roster simply hasn't synced an opt-in. (Without this carve-out a freshly-created
    /// Click with no children could never recover its key after a wipe.)
    func test_correctEscrow_withNoRosterWitness_stillRecovers() async throws {
        let oldIdentity = makeIdentity()
        let newIdentity = makeIdentity()
        let accountID = UUID()
        let clickID = UUID()
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let durability = GroupKeyDurabilityService(storagePort: port, vaultCrypto: vault)

        // v1 under the OLD identity, CORRECT escrow, but NO child opted in (empty roster → no witness).
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(accountID, oldIdentity.publicKey)])
        await durability.backUpGroupKey(groupKey, versionID: v1.versionID, clickID: clickID)

        // RECOVERY: no roster content wrap exists for v1, so validation treats it as "nothing to break"
        // and recovers. Without the carve-out this would be wrongly skipped.
        let recovered = await durability.recoverAndReWrap(
            clickID: clickID, accountID: accountID, identityPublicKey: newIdentity.publicKey)
        XCTAssertEqual(recovered, 1, "a correct escrow with no roster witness still recovers (no-witness = validated)")

        // The fresh identity now holds v1 (heldGroupKeyVersion is non-nil for the version it re-wrapped).
        let held = try await service.fetchHeldGroupKeys(clickID: clickID, identity: newIdentity)
        XCTAssertEqual(held[v1.versionID]?.key, groupKey, "the correct v1 key is installed under the fresh identity")
    }

    // MARK: - Recovery with nothing escrowed is a graceful no-op

    func test_recovery_withNoEscrow_isNoOp() async throws {
        let api = StatefulKeyDistributionApi(currentAccountID: UUID())
        let port = ApiClientStoragePort(api: api)
        let durability = GroupKeyDurabilityService(
            storagePort: port, vaultCrypto: VaultCryptoService(vaultKey: VaultKey.generate()))
        let recovered = await durability.recoverAndReWrap(
            clickID: UUID(), accountID: UUID(), identityPublicKey: makeIdentity().publicKey)
        XCTAssertEqual(recovered, 0, "no escrow → nothing to recover, and no throw")
    }

    // MARK: - Admit validate-before-share: a DIVERGENT held key must NOT propagate or escrow (#503 A1)

    /// Build a bootstrapped admin `CryptoCore` over the stateful family-6 double (software identity key —
    /// the SE path is device-only). Returns the core, its published identity public key, and the matching
    /// `GroupKeyService` so the test can establish a Click's group key for the admin's own identity.
    private func makeAdminCore(accountID: UUID, api: StatefulKeyDistributionApi)
        throws -> (core: CryptoCore, pub: P256.KeyAgreement.PublicKey, service: GroupKeyService,
                   idStore: IdentityKeyStore, vaultStore: VaultKeyStore) {
        let suffix = UUID().uuidString
        let idStore = IdentityKeyStore(account: "gkd.id.\(suffix)", forceSoftwareKey: true)
        let vaultStore = VaultKeyStore(account: "gkd.vault.\(suffix)")
        let port = ApiClientStoragePort(api: api)
        let core = CryptoCore(identityKeyStore: idStore, vaultKeyStore: vaultStore, storagePort: port)
        let pubData = try core.bootstrap()
        let pub = try P256.KeyAgreement.PublicKey(x963Representation: pubData)
        return (core, pub, GroupKeyService(storagePort: port), idStore, vaultStore)
    }

    /// THE issue-#503 regression (admit, the carrier). The admin HOLDS a v1 group key whose bytes DIVERGE
    /// from the key the Click's content was sealed under (the #502 byte-divergence class, reached here by
    /// upsert-overwriting the admin's own v1 wrap with a different key AFTER the child was opted in under
    /// the correct one). An unguarded admit would unwrap that divergent held key, hand it to the new member,
    /// and re-escrow it — so BOTH members would then hold a key that decrypts nothing. The fix VALIDATES the
    /// admin's held key against the roster content BEFORE sharing; a divergent key THROWS
    /// `DivergentGroupKeyError` and aborts — nothing wrapped for the new member, nothing escrowed.
    func test_admit_divergentHeldKey_throws_doesNotPropagateNorEscrow() async throws {
        let newcomer = makeIdentity()
        let adminID = UUID(), newcomerID = UUID()
        let clickID = UUID()
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let api = StatefulKeyDistributionApi(currentAccountID: adminID)
        let (core, adminPub, service, idStore, vaultStore) = try makeAdminCore(accountID: adminID, api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }

        // The newcomer publishes an identity key (so a missing-pubkey throw can't be confused with the
        // validation throw).
        api.pubkeys[newcomerID] = newcomer.publicKey.x963Representation.base64EncodedString()

        // 1. Establish v1 with the CORRECT key, distributed to the admin's identity.
        let correctKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: correctKey, members: [(adminID, adminPub)])

        // 2. Opt a child in under the CORRECT key (so the roster has a content wrap to witness).
        let (childCK, childCT) = try enrol(Data("child face".utf8), vault: vault)
        let childID = UUID()
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
                                         ciphertextBase64: childCT.base64EncodedString(), modelVersion: "mfn-v1")
        api.optins[clickID] = [childID]
        try await service.optInPerson(
            personID: childID, contentKey: childCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: correctKey, version: v1.version))

        // 3. DIVERGE the admin's held key: upsert-overwrite the admin's OWN v1 wrap with a DIFFERENT key,
        //    wrapped under the admin's real identity public key. `distribute_group_key` upserts per
        //    (version, account), so the admin now recovers `divergentKey` for v1 — but the content is still
        //    sealed under `correctKey`. Wrapping directly through the port (no pubkey lookup) keeps the
        //    divergence setup self-contained.
        let divergentKey = GroupKey.generate()
        XCTAssertNotEqual(divergentKey, correctKey)
        let port = ApiClientStoragePort(api: api)
        _ = try await port.distributeGroupKey(
            clickID: clickID, version: v1.version,
            memberWraps: [GroupKeyMemberWrap(
                accountID: adminID,
                wrappedGroupKey: try KeyWrap.wrap(divergentKey.symmetricKey, under: adminPub))])

        // Sanity: the admin now holds the DIVERGENT key for v1 (the overwrite landed). `loadOrCreate` is
        // idempotent — it returns the SAME identity the bootstrap established.
        let adminIdentity = try idStore.loadOrCreate()
        let adminHeld = try await service.fetchHeldGroupKeys(clickID: clickID, identity: adminIdentity)
        XCTAssertEqual(adminHeld[v1.versionID]?.key, divergentKey, "the admin's v1 wrap was overwritten with the divergent key")

        // 4. ADMIT the newcomer. The admin's held key is divergent → validation fails → throw + abort.
        do {
            try await core.distributeCurrentGroupKey(toNewMember: newcomerID, inClick: clickID)
            XCTFail("admit must ABORT when the admin's held key diverges from the content (#503)")
        } catch let error as CryptoCore.DivergentGroupKeyError {
            XCTAssertEqual(error.clickID, clickID)
            XCTAssertEqual(error.version, v1.version)
        }

        // 5a. The new member was NOT wrapped — they hold nothing for the Click.
        api.currentAccountID = newcomerID
        let newcomerHeld = try await service.fetchHeldGroupKeys(clickID: clickID, identity: newcomer)
        XCTAssertTrue(newcomerHeld.isEmpty, "a divergent admit must NOT wrap the current key for the new member")

        // 5b. Nothing was re-escrowed for the admin (the divergent key never entered the vault escrow).
        XCTAssertNil(api.groupKeyVaultWrapBase64(versionID: v1.versionID, accountID: adminID),
                     "a divergent admit must NOT escrow the bad key")
    }

    /// The admit happy path through the SAME validation: a CORRECT held key proceeds normally — the new
    /// member is wrapped for the current key (and recovers it byte-for-byte), and the key is escrowed. This
    /// proves the #503 guard discriminates a correct key from a divergent one (it does not block the good case).
    func test_admit_correctHeldKey_proceedsNormally_andEscrows() async throws {
        let newcomer = makeIdentity()
        let adminID = UUID(), newcomerID = UUID()
        let clickID = UUID()
        let vault = VaultCryptoService(vaultKey: VaultKey.generate())

        let api = StatefulKeyDistributionApi(currentAccountID: adminID)
        let (core, adminPub, service, idStore, vaultStore) = try makeAdminCore(accountID: adminID, api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        api.pubkeys[newcomerID] = newcomer.publicKey.x963Representation.base64EncodedString()

        // v1 with the CORRECT key, a child opted in under it (a content wrap to witness).
        let correctKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: correctKey, members: [(adminID, adminPub)])
        let (childCK, childCT) = try enrol(Data("child face".utf8), vault: vault)
        let childID = UUID()
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
                                         ciphertextBase64: childCT.base64EncodedString(), modelVersion: "mfn-v1")
        api.optins[clickID] = [childID]
        try await service.optInPerson(
            personID: childID, contentKey: childCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: correctKey, version: v1.version))

        // ADMIT — the held key is correct, so this proceeds: wraps for the new member + escrows.
        try await core.distributeCurrentGroupKey(toNewMember: newcomerID, inClick: clickID)

        // The new member recovers the SAME current key (byte-for-byte), still at v1 (no rotation).
        api.currentAccountID = newcomerID
        let newcomerHeld = try await service.fetchHeldGroupKeys(clickID: clickID, identity: newcomer)
        XCTAssertEqual(newcomerHeld[v1.versionID]?.key, correctKey,
                       "a correct admit hands the new member the current key, byte-for-byte")

        // The current key was escrowed under the admin's vault key (validated-before-escrow, #503 A2).
        XCTAssertNotNil(api.groupKeyVaultWrapBase64(versionID: v1.versionID, accountID: adminID),
                        "a correct admit escrows the validated current key")
    }

    /// The childless-Click carve-out: a Click with NO opted-in content to witness still SHARES fine. The
    /// admit validation treats the no-witness case as validated (mirrors the #502 carve-out), so a
    /// brand-new childless Click can still admit a member.
    func test_admit_childlessClick_noWitness_sharesFine() async throws {
        let newcomer = makeIdentity()
        let adminID = UUID(), newcomerID = UUID()
        let clickID = UUID()

        let api = StatefulKeyDistributionApi(currentAccountID: adminID)
        let (core, adminPub, service, idStore, vaultStore) = try makeAdminCore(accountID: adminID, api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        api.pubkeys[newcomerID] = newcomer.publicKey.x963Representation.base64EncodedString()

        // v1 distributed to the admin, but NO child opted in (no roster content wrap → no witness).
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(adminID, adminPub)])

        // ADMIT — with no witness the validation passes (carve-out), so the share proceeds.
        try await core.distributeCurrentGroupKey(toNewMember: newcomerID, inClick: clickID)

        api.currentAccountID = newcomerID
        let newcomerHeld = try await service.fetchHeldGroupKeys(clickID: clickID, identity: newcomer)
        XCTAssertEqual(newcomerHeld[v1.versionID]?.key, groupKey,
                       "a childless Click (no witness) still shares its current key to the new member")
    }
}

// MARK: - A StoragePort whose escrow write always throws (best-effort backup test)

/// A minimal `StoragePort` that fails ONLY `putGroupKeyVaultWrap`, to prove backup swallows the error.
/// Every other method is an unused stub (the best-effort backup test calls only the escrow write).
private final class ThrowingPutVaultWrapPort: StoragePort {
    private(set) var putAttempted = false
    struct Boom: Error {}

    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: Data) async throws {
        putAttempted = true
        throw Boom()
    }

    func storeOwnedTemplate(personID: UUID, templateIndex: Int, embeddingCiphertext: Data, wrappedContentKey: Data, modelVersion: String) async throws {}
    func storeOwnedTemplateSet(personID: UUID, templateCiphertexts: [Data], wrappedContentKey: Data, modelVersion: String) async throws {}
    func restoreOwnedTemplateCiphertexts(personID: UUID, templateCiphertexts: [Data], modelVersion: String) async throws {}
    func fetchAccountPublicKey(accountID: UUID) async throws -> Data? { nil }
    func storeGroupContentKeyWrap(personID: UUID, groupKeyVersionID: UUID, wrappedContentKey: Data) async throws {}
    func storeContentKeyWraps(personID: UUID, wraps: [ContentKeyWrapEntry]) async throws {}
    @discardableResult
    func distributeGroupKey(clickID: UUID, version: Int, memberWraps: [GroupKeyMemberWrap]) async throws -> UUID { UUID() }
    @discardableResult
    func rotateGroupKey(clickID: UUID, expectedVersion: Int, newVersion: Int, memberWraps: [GroupKeyMemberWrap], rewrappedContentKeys: [GroupRewrappedContentKey], nameReseals: GroupNameReSeals, removedAccountID: UUID?) async throws -> UUID { UUID() }
    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputEntry] { [] }
    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapEntry] { [] }
    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextEntry] { [] }
    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapEntry] { [] }
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> Data? { nil }
    func listMyPeopleClickExposure(personID: UUID) async throws -> [PersonClickExposureID] { [] }
}
