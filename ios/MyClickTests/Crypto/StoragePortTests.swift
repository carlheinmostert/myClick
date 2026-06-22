import XCTest
import CryptoKit
@testable import MyClick

/// Tests for the Storage Port adapter (data-model.md §2; PROTOCOL.md §5).
///
/// The Storage Port "traffics *only* in opaque ciphertext and identifiers. It never
/// carries plaintext, and it never carries an app-domain concept" (data-model §2). The
/// adapter implements the port by calling the family-6 RPCs (the only family the adapter
/// calls). These tests use a **mock** family-6 surface (`MockKeyDistributionApi`) so the
/// adapter is exercised without a live magic-link session — a live end-to-end test needs
/// an authenticated session, which is not wired yet (noted, not blocked on).
final class StoragePortTests: XCTestCase {

    // MARK: - store: owner-path seal goes out as ciphertext + ids only

    func test_storeOwnedEmbedding_sendsCiphertextAndWrap_toRpcs() async throws {
        let mock = MockKeyDistributionApi()
        let port = ApiClientStoragePort(api: mock)
        let personID = UUID()

        let vault = VaultCryptoService(vaultKey: VaultKey.generate())
        let plaintext = Data("a child's embedding".utf8)
        let sealed = try vault.encryptEmbedding(plaintext)

        try await port.storeOwnedTemplate(
            personID: personID,
            templateIndex: 2,
            embeddingCiphertext: sealed.embeddingCiphertext,
            wrappedContentKey: sealed.wrappedContentKey,
            modelVersion: "mfn-v1")

        // store_embedding got the OPAQUE ciphertext (base64), the slot index, model version.
        XCTAssertEqual(mock.storedEmbeddings.count, 1)
        let e = try XCTUnwrap(mock.storedEmbeddings.first)
        XCTAssertEqual(e.personID, personID)
        XCTAssertEqual(e.templateIndex, 2)
        XCTAssertEqual(e.modelVersion, "mfn-v1")
        XCTAssertEqual(Data(base64Encoded: e.ciphertextBase64), sealed.embeddingCiphertext)

        // put_content_key_wraps got exactly one VAULT wrap (no group wrap — Slice 3).
        XCTAssertEqual(mock.contentKeyWraps.count, 1)
        let putw = try XCTUnwrap(mock.contentKeyWraps.first)
        XCTAssertEqual(putw.personID, personID)
        XCTAssertEqual(putw.wraps.count, 1)
        let w = try XCTUnwrap(putw.wraps.first)
        XCTAssertEqual(w.wrappedUnder, .vaultKey)
        XCTAssertNil(w.groupKeyVersionID)
        XCTAssertEqual(Data(base64Encoded: w.wrappedContentKeyBase64), sealed.wrappedContentKey)
    }

    /// THE SERVER-CAN'T-DECRYPT INVARIANT AT THE PORT BOUNDARY (§5.2): nothing handed to
    /// the port equals the plaintext embedding or the plaintext content key.
    func test_storeOwnedEmbedding_neverHandsPlaintextToThePort() async throws {
        let mock = MockKeyDistributionApi()
        let port = ApiClientStoragePort(api: mock)

        let vault = VaultCryptoService(vaultKey: VaultKey.generate())
        let plaintextEmbedding = Data("PLAINTEXT-FACE-VECTOR".utf8)
        let sealed = try vault.encryptEmbedding(plaintextEmbedding)

        try await port.storeOwnedTemplate(
            personID: UUID(), templateIndex: 0,
            embeddingCiphertext: sealed.embeddingCiphertext,
            wrappedContentKey: sealed.wrappedContentKey,
            modelVersion: "mfn-v1")

        // Reconstitute every byte payload the port handed the RPC layer.
        var allBytes = Data()
        for e in mock.storedEmbeddings { allBytes.append(Data(base64Encoded: e.ciphertextBase64) ?? Data()) }
        for p in mock.contentKeyWraps {
            for w in p.wraps { allBytes.append(Data(base64Encoded: w.wrappedContentKeyBase64) ?? Data()) }
        }
        // The plaintext embedding must appear nowhere in what crossed the port.
        XCTAssertNil(allBytes.range(of: plaintextEmbedding))
    }

    func test_storeOwnedTemplateSet_oneWrap_manyEmbeddings() async throws {
        let mock = MockKeyDistributionApi()
        let port = ApiClientStoragePort(api: mock)
        let personID = UUID()

        let vault = VaultCryptoService(vaultKey: VaultKey.generate())
        let templates = (0..<6).map { Data("t\($0)".utf8) }
        let sealed = try vault.sealTemplateSet(templates)

        try await port.storeOwnedTemplateSet(
            personID: personID,
            templateCiphertexts: sealed.templateCiphertexts,
            wrappedContentKey: sealed.wrappedContentKey,
            modelVersion: "mfn-v1")

        // Six embeddings stored at slots 0..5; exactly one vault content-key wrap.
        XCTAssertEqual(mock.storedEmbeddings.count, 6)
        XCTAssertEqual(mock.storedEmbeddings.map(\.templateIndex), Array(0..<6))
        XCTAssertEqual(mock.contentKeyWraps.count, 1)
        XCTAssertEqual(mock.contentKeyWraps.first?.wraps.map(\.wrappedUnder), [.vaultKey])
    }

    // MARK: - fetch + publish opaque pass-through

    func test_fetchAccountPubkey_returnsOpaqueBytes() async throws {
        let mock = MockKeyDistributionApi()
        let id = UUID()
        let pub = Data([0x04, 0xAB, 0xCD])
        mock.pubkeys[id] = pub.base64EncodedString()
        let port = ApiClientStoragePort(api: mock)

        let got = try await port.fetchAccountPublicKey(accountID: id)
        XCTAssertEqual(got, pub)
    }

    func test_fetchAccountPubkey_unknownAccount_isNil() async throws {
        let port = ApiClientStoragePort(api: MockKeyDistributionApi())
        let got = try await port.fetchAccountPublicKey(accountID: UUID())
        XCTAssertNil(got)
    }

    // MARK: - fetchMyPersonVaultWrap (migration 0029) — opaque pass-through + nil handling

    /// FIX A: the vault-wrap read returns the opaque wrap bytes byte-for-byte (decoding the server's
    /// base64 the same way as every other opaque read), so the content key can be recovered home-Click-
    /// independently. The mock records the vault wrap on `putContentKeyWraps`; the port reads it back.
    func test_fetchMyPersonVaultWrap_returnsOpaqueBytes() async throws {
        let mock = MockKeyDistributionApi()
        let personID = UUID()
        let wrap = Data((0..<60).map { _ in UInt8.random(in: 0...255) })   // a realistic wrap length (>64 b64 chars)
        try await mock.putContentKeyWraps(personID: personID,
                                          wraps: [.vault(wrappedContentKeyBase64: wrap.base64EncodedString())])
        let port = ApiClientStoragePort(api: mock)

        let got = try await port.fetchMyPersonVaultWrap(personID: personID)
        XCTAssertEqual(got, wrap, "the vault wrap round-trips byte-for-byte through the opaque read")
    }

    /// No vault wrap for the person → `nil` (distinct from empty Data), so the caller falls back to the
    /// group-key recovery path rather than treating an absent wrap as a zero-length key.
    func test_fetchMyPersonVaultWrap_absent_isNil() async throws {
        let port = ApiClientStoragePort(api: MockKeyDistributionApi())
        let got = try await port.fetchMyPersonVaultWrap(personID: UUID())
        XCTAssertNil(got)
    }

    // MARK: - the port is opaque: a raw blob round-trips through store/fetch unmodified

    func test_storedCiphertext_isReturnedByteForByte() async throws {
        let mock = MockKeyDistributionApi()
        let port = ApiClientStoragePort(api: mock)
        let personID = UUID()
        let opaque = Data((0..<300).map { _ in UInt8.random(in: 0...255) })

        try await port.storeOwnedTemplate(
            personID: personID, templateIndex: 5,
            embeddingCiphertext: opaque,
            wrappedContentKey: Data([0x01, 0x02]),
            modelVersion: "m")

        let e = try XCTUnwrap(mock.storedEmbeddings.first)
        XCTAssertEqual(Data(base64Encoded: e.ciphertextBase64), opaque)   // byte-for-byte
    }
}
