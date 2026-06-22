import XCTest
import CryptoKit
@testable import MyClick

/// Tests for the account vault key and its iCloud Keychain escrow (PROTOCOL.md §3.1, §10).
///
/// The vault key is an AES-256 symmetric key that wraps the owner's own content keys
/// (§3.1). Recovery is by **iCloud Keychain escrow** (§3.2, §10.2): the portable secret is
/// escrowed so that "a parent recovering a lost phone signs in with their Apple ID". The
/// escrow item is `kSecAttrSynchronizable = true` — that is what places it in the iCloud
/// Keychain rather than the device-only keychain.
///
/// CAVEAT: the simulator keychain does not actually sync to iCloud. These tests verify the
/// *local* round-trip and the synchronisable attribute on the stored item; true cross-device
/// recovery is an Apple-platform behaviour exercised on hardware (DeviceTests note).
final class VaultKeyStoreTests: XCTestCase {

    private func makeStore() -> VaultKeyStore {
        VaultKeyStore(account: "vault-key.test.\(UUID().uuidString)")
    }

    func test_loadOrCreate_returnsAKey() throws {
        let store = makeStore()
        defer { store.deleteForTesting() }
        let key = try store.loadOrCreate()
        XCTAssertEqual(key.symmetricKey.rawBytes.count, 32)   // AES-256
    }

    func test_loadOrCreate_isStable_sameKeyAcrossCalls() throws {
        let store = makeStore()
        defer { store.deleteForTesting() }
        let first = try store.loadOrCreate()
        let second = try store.loadOrCreate()
        XCTAssertEqual(first.symmetricKey.rawBytes, second.symmetricKey.rawBytes)
    }

    /// The escrow → recovery round-trip: a key escrowed by one store instance is recovered
    /// by a fresh store instance for the same account (the new-device recovery shape — a new
    /// `VaultKeyStore` reading the same escrowed item, §10.2).
    func test_escrowThenRecover_roundTrips() throws {
        let account = "vault-key.test.\(UUID().uuidString)"
        let writer = VaultKeyStore(account: account)
        defer { writer.deleteForTesting() }

        let original = try writer.loadOrCreate()

        // A brand-new store object for the same account ≈ "new device, same Apple ID" —
        // it must recover the escrowed key, not mint a fresh one.
        let recovering = VaultKeyStore(account: account)
        let recovered = try recovering.loadOrCreate()

        XCTAssertEqual(recovered.symmetricKey.rawBytes, original.symmetricKey.rawBytes)
    }

    func test_distinctAccounts_haveDistinctVaultKeys() throws {
        let a = makeStore()
        let b = makeStore()
        defer { a.deleteForTesting(); b.deleteForTesting() }
        XCTAssertNotEqual(try a.loadOrCreate().symmetricKey.rawBytes,
                          try b.loadOrCreate().symmetricKey.rawBytes)
    }

    func test_escrowItem_isMarkedSynchronizable_forICloudKeychain() throws {
        let store = makeStore()
        defer { store.deleteForTesting() }
        _ = try store.loadOrCreate()
        // The escrow item must be synchronizable — that attribute is what routes it to the
        // iCloud Keychain (the recovery channel) rather than the device-only keychain.
        XCTAssertTrue(try store.storedItemIsSynchronizable())
    }
}
