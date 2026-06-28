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
    @discardableResult
    func distributeGroupKey(clickID: UUID, version: Int, memberWraps: [GroupKeyMemberWrap]) async throws -> UUID { UUID() }
    @discardableResult
    func rotateGroupKey(clickID: UUID, expectedVersion: Int, newVersion: Int, memberWraps: [GroupKeyMemberWrap], rewrappedContentKeys: [GroupRewrappedContentKey], nameReseals: GroupNameReSeals, removedAccountID: UUID?) async throws -> UUID { UUID() }
    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputEntry] { [] }
    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapEntry] { [] }
    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextEntry] { [] }
    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapEntry] { [] }
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> Data? { nil }
}
