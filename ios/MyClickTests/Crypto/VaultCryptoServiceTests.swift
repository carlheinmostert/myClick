import XCTest
import CryptoKit
@testable import MyClick

/// Tests for `VaultCryptoService` — the owner-path content-key wrapping (PROTOCOL.md §4.1
/// step 7, §6.3, data-model.md §4.1).
///
/// The wrap chain on the *vault side*:
///   1. A fresh per-person **content key** encrypts the person's template (the embedding).
///   2. That content key is wrapped under the account **vault key** (owner-private access).
///
/// The group-key wrap (the same content key also wrapped under each Click group key) is
/// **Slice 4** and is deliberately absent here — `VaultCryptoService` exposes only the
/// vault-side seam. The decrypt path is the mirror: unwrap the content key with the vault
/// key, then decrypt the embedding.
final class VaultCryptoServiceTests: XCTestCase {

    private let vault = VaultKey.generate()

    func test_encryptThenDecrypt_roundTripsTheEmbedding() throws {
        let service = VaultCryptoService(vaultKey: vault)
        let embedding = Data((0..<2048).map { UInt8($0 & 0xFF) })   // ~2048-byte face vector (§2)

        let sealed = try service.encryptEmbedding(embedding)
        let recovered = try service.decryptEmbedding(
            ciphertext: sealed.embeddingCiphertext,
            wrappedContentKey: sealed.wrappedContentKey)

        XCTAssertEqual(recovered, embedding)
    }

    func test_eachPerson_getsAFreshContentKey() throws {
        let service = VaultCryptoService(vaultKey: vault)
        let a = try service.newPersonContentKey()
        let b = try service.newPersonContentKey()
        XCTAssertNotEqual(a.rawBytes, b.rawBytes)
    }

    /// Six templates for one person share that person's single content key (§4.3, §6.3:
    /// "each person has a single content-key that encrypts their template set").
    func test_sixTemplates_oneContentKey_allDecrypt() throws {
        let service = VaultCryptoService(vaultKey: vault)
        let contentKey = try service.newPersonContentKey()
        let wrapped = try service.wrapContentKeyUnderVault(contentKey)

        let templates = (0..<6).map { Data("template-\($0)".utf8) }
        let ciphertexts = try templates.map { try service.encryptTemplate($0, with: contentKey) }

        // Unwrap once, decrypt all six.
        let unwrapped = try service.unwrapContentKeyFromVault(wrapped)
        for (i, ct) in ciphertexts.enumerated() {
            XCTAssertEqual(try service.decryptTemplate(ct, with: unwrapped), templates[i])
        }
    }

    /// Sealing a whole template set yields one wrap and N ciphertexts, all openable with
    /// that single wrap (the §6.3 "one content key per person" shape, in one call).
    func test_sealTemplateSet_oneWrap_manyCiphertexts_allDecrypt() throws {
        let service = VaultCryptoService(vaultKey: vault)
        let templates = (0..<6).map { Data("t\($0)".utf8) }

        let sealed = try service.sealTemplateSet(templates)
        XCTAssertEqual(sealed.templateCiphertexts.count, 6)

        let contentKey = try service.unwrapContentKeyFromVault(sealed.wrappedContentKey)
        for (i, ct) in sealed.templateCiphertexts.enumerated() {
            XCTAssertEqual(try service.decryptTemplate(ct, with: contentKey), templates[i])
        }
    }

    func test_wrappedContentKey_doesNotRevealTheContentKey() throws {
        let service = VaultCryptoService(vaultKey: vault)
        let contentKey = try service.newPersonContentKey()
        let wrapped = try service.wrapContentKeyUnderVault(contentKey)
        XCTAssertNil(wrapped.range(of: contentKey.rawBytes))   // sealed, not encoded
    }

    /// THE SERVER-CAN'T-DECRYPT INVARIANT (§1.1, §5.2). A different account's vault key
    /// (stand-in for "anyone without the owner's key", including the server) cannot unwrap
    /// the content key, so it cannot reach the embedding.
    func test_foreignVaultKey_cannotUnwrap_serverCannotDecrypt() throws {
        let owner = VaultCryptoService(vaultKey: VaultKey.generate())
        let attacker = VaultCryptoService(vaultKey: VaultKey.generate())

        let sealed = try owner.encryptEmbedding(Data("a child's face vector".utf8))

        // The attacker holds only the ciphertext + wrap (exactly what the server holds, §5.1)
        // but not the owner's vault key. Unwrap must fail.
        XCTAssertThrowsError(
            try attacker.decryptEmbedding(
                ciphertext: sealed.embeddingCiphertext,
                wrappedContentKey: sealed.wrappedContentKey))
    }

    func test_tamperedEmbeddingCiphertext_failsToDecrypt() throws {
        let service = VaultCryptoService(vaultKey: vault)
        var sealed = try service.encryptEmbedding(Data("x".utf8))
        sealed.embeddingCiphertext[sealed.embeddingCiphertext.count - 1] ^= 0xFF
        XCTAssertThrowsError(
            try service.decryptEmbedding(
                ciphertext: sealed.embeddingCiphertext,
                wrappedContentKey: sealed.wrappedContentKey))
    }
}
