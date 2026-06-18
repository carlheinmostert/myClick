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
