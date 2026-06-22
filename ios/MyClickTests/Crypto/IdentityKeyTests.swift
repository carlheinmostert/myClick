import XCTest
import CryptoKit
@testable import MyClick

/// Tests for the account identity key (PROTOCOL.md §3.1 / §2 "Account identity key").
///
/// The identity key is an ECC P-256 keypair generated in the Secure Enclave; the private
/// half is non-exportable and never leaves the chip. On the iOS Simulator there is no
/// Secure Enclave (`SecureEnclave.isAvailable == false`), so these tests exercise the
/// keypair contract through the same `IdentityKeyStore` abstraction the device uses, with
/// the simulator/no-SE fallback path. The *device* SE path is verified on hardware
/// (mirrors `RosterCryptoKey`'s SE-wrapping caveat) — see the DeviceTests note.
final class IdentityKeyTests: XCTestCase {

    private func makeStore() -> IdentityKeyStore {
        // Unique account label per test so simulator keychain state never leaks between runs.
        IdentityKeyStore(account: "identity-key.test.\(UUID().uuidString)")
    }

    func test_loadOrCreate_producesAPublicKey() throws {
        let store = makeStore()
        defer { store.deleteForTesting() }

        let key = try store.loadOrCreate()
        // The public key is publishable (this is what goes to publish_identity_key).
        XCTAssertFalse(key.publicKeyData.isEmpty)
    }

    func test_loadOrCreate_isStable_sameKeyAcrossCalls() throws {
        let store = makeStore()
        defer { store.deleteForTesting() }

        let first = try store.loadOrCreate()
        let second = try store.loadOrCreate()
        // Same persisted identity: the published public key must not change between calls.
        XCTAssertEqual(first.publicKeyData, second.publicKeyData)
    }

    /// BUG-1 consistent-key invariant: a SEPARATE `IdentityKeyStore` instance pointed at the SAME
    /// Keychain tag loads the SAME key — it never mints a divergent fresh one. This is exactly what the
    /// DEBUG account switcher relies on: every `repoint`/launch-restore constructs a fresh
    /// `IdentityKeyStore(account: tag)`, so if a second instance on the same tag minted a NEW key, the
    /// loaded private key would no longer match the pubkey the account's group_key_wrap rows were sealed
    /// to — the orphaned-wrap failure. "Mint once per tag; load it thereafter."
    func test_loadOrCreate_isStable_acrossSeparateStoreInstancesOnTheSameTag() throws {
        let tag = "identity-key.test.\(UUID().uuidString)"
        let first = IdentityKeyStore(account: tag)
        defer { first.deleteForTesting() }

        let minted = try first.loadOrCreate()
        // A brand-new store instance on the SAME tag must load the SAME key, not mint a new one.
        let reloaded = try IdentityKeyStore(account: tag).loadOrCreate()
        XCTAssertEqual(minted.publicKeyData, reloaded.publicKeyData,
                       "A second store on the same tag must LOAD the existing key, never mint a divergent one (orphaned-wrap guard).")
    }

    func test_distinctAccounts_produceDistinctKeys() throws {
        let a = makeStore()
        let b = makeStore()
        defer { a.deleteForTesting(); b.deleteForTesting() }

        let ka = try a.loadOrCreate()
        let kb = try b.loadOrCreate()
        XCTAssertNotEqual(ka.publicKeyData, kb.publicKeyData)
    }

    func test_publicKeyData_isValidP256() throws {
        let store = makeStore()
        defer { store.deleteForTesting() }

        let key = try store.loadOrCreate()
        // The published bytes must parse back as a P-256 public key (x963 representation).
        XCTAssertNoThrow(try P256.KeyAgreement.PublicKey(x963Representation: key.publicKeyData))
    }
}
