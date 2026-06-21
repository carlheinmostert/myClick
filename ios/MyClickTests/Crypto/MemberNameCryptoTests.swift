import XCTest
import CryptoKit
@testable import MyClick

/// Tests for the server-blind ACCOUNT DISPLAY NAME crypto seams (migration 0027 / design
/// 2026-06-21-server-blind-member-names-design.md). Four name-visibility paths, each sealed under the
/// key its reader holds — proven here to round-trip under the right key, hide the plaintext, and
/// FAIL-CLOSED under a wrong key:
///   * SELF      → the account VAULT key      (`sealOwnDisplayName` / `openOwnDisplayName`)
///   * CO-MEMBER → the Click GROUP key         (`sealMemberName` / `openMemberName`, group-key field)
///   * INVITER   → the Click GROUP key (invite) (`sealInviterName`)
///   * PENDING   → the inviter IDENTITY PUBKEY  (`sealNameForInviter` / `openPendingMemberName`, ECIES)
///
/// These run on the iOS Simulator, which uses a SOFTWARE P-256 identity key (no Secure Enclave); they
/// prove the construction and the software wrap/unwrap round-trip. The DEVICE Secure-Enclave ECDH path
/// is device-only (the same caveat as `IdentityKeyTests` / `StoragePortGroupTests`) — but the bug
/// surface here is the seal/open boundary, not the Enclave, so the simulator is a faithful reproduction.
final class MemberNameCryptoTests: XCTestCase {

    private func makeCore(api: KeyDistributionApi = MockKeyDistributionApi()) -> (CryptoCore, IdentityKeyStore, VaultKeyStore) {
        let suffix = UUID().uuidString
        let idStore = IdentityKeyStore(account: "mn.id.\(suffix)")
        let vaultStore = VaultKeyStore(account: "mn.vault.\(suffix)")
        let core = CryptoCore(
            identityKeyStore: idStore,
            vaultKeyStore: vaultStore,
            storagePort: ApiClientStoragePort(api: api))
        return (core, idStore, vaultStore)
    }

    // MARK: - SELF — under the vault key

    /// The self display name round-trips under the account's own vault key (the cross-device self-view).
    func test_ownDisplayName_roundTripsUnderTheVaultKey() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let name = "Carl-Hein Mostert"   // a real name with a hyphen + non-ASCII-adjacent chars
        let ciphertext = try core.sealOwnDisplayName(name)
        XCTAssertEqual(try core.openOwnDisplayName(ciphertext), name)
    }

    /// The self-name ciphertext does NOT reveal the plaintext — the server holding only the ciphertext
    /// cannot read the name (the server-can't-decrypt invariant, for the account's own name).
    func test_ownDisplayName_ciphertextDoesNotRevealThePlaintext() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let ciphertext = try core.sealOwnDisplayName("Greenfield Marketing")
        XCTAssertNil(ciphertext.range(of: Data("Greenfield Marketing".utf8)),
                     "the plaintext self name never appears in the ciphertext")
    }

    /// A DIFFERENT account's vault key cannot open the self name (fail-closed): only this account, on
    /// any of its own devices (the escrowed vault key), can read its own name.
    func test_ownDisplayName_wrongVaultKey_failsClosed() throws {
        let (coreA, idA, vaultA) = makeCore()
        let (coreB, idB, vaultB) = makeCore()
        defer { idA.deleteForTesting(); vaultA.deleteForTesting(); idB.deleteForTesting(); vaultB.deleteForTesting() }
        _ = try coreA.bootstrap()
        _ = try coreB.bootstrap()

        let ciphertext = try coreA.sealOwnDisplayName("Account A")
        // Account B (a different vault key) opening A's self name → fail-closed (nil), never B's guess.
        XCTAssertNil(try coreB.openOwnDisplayName(ciphertext))
    }

    /// A nil / empty ciphertext (name not set yet) reads back as nil (fail-closed, the placeholder path),
    /// never a crash.
    func test_ownDisplayName_unset_readsNil() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()
        XCTAssertNil(try core.openOwnDisplayName(nil))
        XCTAssertNil(try core.openOwnDisplayName(Data()))
    }

    /// Opening the self name before bootstrap fails loud (never a fresh vault key that could decrypt
    /// the wrong thing).
    func test_ownDisplayName_beforeBootstrap_throwsNotBootstrapped() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        XCTAssertThrowsError(try core.openOwnDisplayName(Data("x".utf8))) { error in
            XCTAssertEqual(error as? CryptoCore.CryptoCoreError, .notBootstrapped)
        }
    }

    // MARK: - CO-MEMBER / INVITER — under the Click GROUP key

    /// A member name sealed under a group key in hand opens back under that key — the create-Click /
    /// invite encrypt-on-write path (the audience is every Click member, who holds the group key).
    func test_memberName_underGroupKeyInHand_roundTrips() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let groupKey = GroupKey.generate()
        let name = "Cat Hermida"

        let ciphertext = try core.sealMemberName(name, underGroupKey: groupKey)
        // Open with the SAME group key via the group-key field seam (a co-member's read).
        let opened = try core.groupKeyService().openField(ciphertext, underGroupKey: groupKey)
        XCTAssertEqual(String(data: opened, encoding: .utf8), name)
    }

    /// The inviter-name seam is the same group-key field seal (used at create_invite); it round-trips
    /// under the group key the invitee holds from the link.
    func test_inviterName_underGroupKeyInHand_roundTrips() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let groupKey = GroupKey.generate()
        let name = "Mr Smith"

        let ciphertext = try core.sealInviterName(name, underGroupKey: groupKey)
        let opened = try core.groupKeyService().openField(ciphertext, underGroupKey: groupKey)
        XCTAssertEqual(String(data: opened, encoding: .utf8), name)
    }

    /// A WRONG group key cannot open a member name (fail-closed): a non-member, holding no group key,
    /// cannot read who the members are.
    func test_memberName_wrongGroupKey_failsClosed() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let right = GroupKey.generate()
        let wrong = GroupKey.generate()

        let ciphertext = try core.sealMemberName("Active Member", underGroupKey: right)
        XCTAssertThrowsError(try core.groupKeyService().openField(ciphertext, underGroupKey: wrong),
                             "a different group key must not open a member name (fail-closed)")
    }

    /// The member-name ciphertext does NOT reveal the plaintext (the server holds only ciphertext).
    func test_memberName_ciphertextDoesNotRevealThePlaintext() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let ciphertext = try core.sealMemberName("Cat Hermida", underGroupKey: GroupKey.generate())
        XCTAssertNil(ciphertext.range(of: Data("Cat Hermida".utf8)),
                     "the plaintext member name never appears in the ciphertext")
    }

    // MARK: - PENDING — under the inviter IDENTITY PUBKEY (ECIES)

    /// The pending name round-trips: the joiner seals it under the inviter's identity PUBLIC key, and
    /// the inviter/admin (holding the matching identity key) opens it — the admit-queue read.
    func test_pendingName_sealedToInviterPubkey_opensWithInviterIdentity() throws {
        // The "inviter/admin" core holds the identity key the joiner seals to.
        let (admin, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let adminPubkey = try admin.bootstrap()   // the identity public key bytes (x963)

        // The joiner (a separate core; the public key is all it needs) seals its name to the admin pubkey.
        let (joiner, jid, jvault) = makeCore()
        defer { jid.deleteForTesting(); jvault.deleteForTesting() }
        _ = try joiner.bootstrap()

        let name = "Pending Parent"
        let ciphertext = try joiner.sealNameForInviter(name, inviterIdentityPubkey: adminPubkey)

        // The admin opens it with its OWN bootstrapped identity key.
        XCTAssertEqual(try admin.openPendingMemberName(ciphertext), name)
    }

    /// A DIFFERENT identity key (a different admin — the multi-admin gap, beta-scoped) cannot open the
    /// pending name (fail-closed to the placeholder), never a wrong/leaked name.
    func test_pendingName_wrongIdentity_failsClosed() throws {
        let (admin, idA, vaultA) = makeCore()
        let (other, idB, vaultB) = makeCore()
        defer { idA.deleteForTesting(); vaultA.deleteForTesting(); idB.deleteForTesting(); vaultB.deleteForTesting() }
        let adminPubkey = try admin.bootstrap()
        _ = try other.bootstrap()

        let ciphertext = try admin.sealNameForInviter("Pending Parent", inviterIdentityPubkey: adminPubkey)
        // A different admin's identity key cannot open it → fail-closed (nil).
        XCTAssertNil(try other.openPendingMemberName(ciphertext))
    }

    /// The pending-name ciphertext does NOT reveal the plaintext (the server holds only ciphertext).
    func test_pendingName_ciphertextDoesNotRevealThePlaintext() throws {
        let (admin, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let pubkey = try admin.bootstrap()
        let ciphertext = try admin.sealNameForInviter("Pending Parent", inviterIdentityPubkey: pubkey)
        XCTAssertNil(ciphertext.range(of: Data("Pending Parent".utf8)),
                     "the plaintext pending name never appears in the ciphertext")
    }

    /// A malformed inviter public key fails LOUD on the seal (never a plaintext name, never a degenerate
    /// ciphertext).
    func test_sealNameForInviter_malformedPubkey_throws() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()
        XCTAssertThrowsError(try core.sealNameForInviter("X", inviterIdentityPubkey: Data([0x00, 0x01, 0x02]))) { error in
            XCTAssertEqual(error as? CryptoCore.SealError, .malformedInviterPublicKey)
        }
    }

    /// A nil / empty pending-name ciphertext reads back nil (not set), never a crash.
    func test_pendingName_unset_readsNil() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()
        XCTAssertNil(try core.openPendingMemberName(nil))
        XCTAssertNil(try core.openPendingMemberName(Data()))
    }

    /// Opening a pending name before bootstrap fails loud (never a fresh identity key).
    func test_pendingName_beforeBootstrap_throwsNotBootstrapped() throws {
        let (core, idStore, vaultStore) = makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        XCTAssertThrowsError(try core.openPendingMemberName(Data("x".utf8))) { error in
            XCTAssertEqual(error as? CryptoCore.CryptoCoreError, .notBootstrapped)
        }
    }

    // MARK: - The KeyWrap ECIES-to-pubkey primitive (the pending-name primitive, directly)

    /// `KeyWrap.sealToPublicKey` + `openFromIdentity` round-trip arbitrary plaintext under a P-256
    /// keypair — the exact construction `sealNameForInviter` uses, exercised directly with a software key.
    func test_keyWrap_sealToPublicKey_roundTripsArbitraryPlaintext() throws {
        let identity = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        let plaintext = Data("a variable-length name, not a 32-byte key".utf8)

        let sealed = try KeyWrap.sealToPublicKey(plaintext, under: identity.publicKey)
        XCTAssertEqual(try KeyWrap.openFromIdentity(sealed, with: identity), plaintext)
    }

    /// A tampered ECIES-sealed plaintext fails to open rather than yielding junk — AES-GCM is
    /// authenticated, which is what makes the pending-name read fail-closed (returns nil) instead of
    /// surfacing attacker-chosen text.
    func test_keyWrap_sealToPublicKey_tampered_failsToOpen() throws {
        let identity = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        var sealed = try KeyWrap.sealToPublicKey(Data("Pending Parent".utf8), under: identity.publicKey)
        sealed[sealed.count - 1] ^= 0xFF
        XCTAssertThrowsError(try KeyWrap.openFromIdentity(sealed, with: identity))
    }

    /// Each `sealToPublicKey` uses a fresh ephemeral keypair, so sealing the same plaintext twice
    /// yields DIFFERENT ciphertext (no deterministic leak across two invites to the same admin).
    func test_keyWrap_sealToPublicKey_isNonDeterministic() throws {
        let identity = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        let plaintext = Data("Pending Parent".utf8)
        let a = try KeyWrap.sealToPublicKey(plaintext, under: identity.publicKey)
        let b = try KeyWrap.sealToPublicKey(plaintext, under: identity.publicKey)
        XCTAssertNotEqual(a, b, "fresh ephemeral per seal → identical plaintext yields different ciphertext")
        // Both still open to the same plaintext.
        XCTAssertEqual(try KeyWrap.openFromIdentity(a, with: identity), plaintext)
        XCTAssertEqual(try KeyWrap.openFromIdentity(b, with: identity), plaintext)
    }
}
