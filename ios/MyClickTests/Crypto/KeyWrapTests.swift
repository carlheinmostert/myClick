import XCTest
import CryptoKit
@testable import MyClick

/// Tests for `KeyWrap` — sealing a symmetric key under a P-256 *public* key so only the
/// holder of the matching private half (the identity key, PROTOCOL.md §3) can open it.
///
/// This is the asymmetric wrap the hierarchy needs: "the identity key (public half) wraps
/// the vault key; its private half unwraps it" (§3.1). The construction is ECIES over
/// P-256 — ephemeral ECDH → HKDF-SHA256 → AES-GCM — matching the ECDH/HKDF/AES-GCM scheme
/// already used on-device in `RosterCryptoKey`.
final class KeyWrapTests: XCTestCase {

    private func softwareIdentityKey() -> IdentityKey {
        IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
    }

    func test_wrapThenUnwrap_recoversTheSymmetricKey() throws {
        let identity = softwareIdentityKey()
        let secret = SymmetricKey(size: .bits256)

        let wrapped = try KeyWrap.wrap(secret, under: identity.publicKey)
        let unwrapped = try KeyWrap.unwrap(wrapped, with: identity)

        XCTAssertEqual(unwrapped.rawBytes, secret.rawBytes)
    }

    func test_wrapped_isNotThePlaintextKey() throws {
        let identity = softwareIdentityKey()
        let secret = SymmetricKey(size: .bits256)

        let wrapped = try KeyWrap.wrap(secret, under: identity.publicKey)

        // The wrap must not contain the raw key bytes anywhere (it is sealed, not encoded).
        XCTAssertFalse(wrapped.range(of: secret.rawBytes) != nil)
        // And it carries the ephemeral public key + GCM box, so it is materially larger.
        XCTAssertGreaterThan(wrapped.count, secret.rawBytes.count)
    }

    func test_unwrap_withWrongIdentity_fails() throws {
        let alice = softwareIdentityKey()
        let mallory = softwareIdentityKey()
        let secret = SymmetricKey(size: .bits256)

        let wrapped = try KeyWrap.wrap(secret, under: alice.publicKey)

        // Mallory's private key derives a different shared secret → GCM open fails.
        XCTAssertThrowsError(try KeyWrap.unwrap(wrapped, with: mallory))
    }

    func test_unwrap_tamperedWrap_fails() throws {
        let identity = softwareIdentityKey()
        let secret = SymmetricKey(size: .bits256)
        var wrapped = try KeyWrap.wrap(secret, under: identity.publicKey)

        wrapped[wrapped.count - 1] ^= 0xFF   // flip a tag byte

        XCTAssertThrowsError(try KeyWrap.unwrap(wrapped, with: identity))
    }

    func test_twoWraps_ofSameKey_differ_freshEphemeral() throws {
        let identity = softwareIdentityKey()
        let secret = SymmetricKey(size: .bits256)

        let a = try KeyWrap.wrap(secret, under: identity.publicKey)
        let b = try KeyWrap.wrap(secret, under: identity.publicKey)

        // A fresh ephemeral keypair per wrap ⇒ identical plaintext seals to different bytes.
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(try KeyWrap.unwrap(a, with: identity).rawBytes,
                       try KeyWrap.unwrap(b, with: identity).rawBytes)
    }

    // MARK: - sealToPublicKey / openFromIdentity

    func test_sealToPublicKey_thenOpenFromIdentity_recoversPlaintext() throws {
        let identity = softwareIdentityKey()
        let plaintext = Data("hello, myClick".utf8)

        let sealed = try KeyWrap.sealToPublicKey(plaintext, under: identity.publicKey)
        let opened = try KeyWrap.openFromIdentity(sealed, with: identity)

        XCTAssertEqual(opened, plaintext)
    }

    func test_sealToPublicKey_sealed_isNotPlaintext() throws {
        let identity = softwareIdentityKey()
        let plaintext = Data("hello, myClick".utf8)

        let sealed = try KeyWrap.sealToPublicKey(plaintext, under: identity.publicKey)

        XCTAssertFalse(sealed.range(of: plaintext) != nil)
        XCTAssertGreaterThan(sealed.count, plaintext.count)
    }

    func test_openFromIdentity_withWrongIdentity_fails() throws {
        let alice = softwareIdentityKey()
        let mallory = softwareIdentityKey()
        let plaintext = Data("secret name".utf8)

        let sealed = try KeyWrap.sealToPublicKey(plaintext, under: alice.publicKey)

        XCTAssertThrowsError(try KeyWrap.openFromIdentity(sealed, with: mallory))
    }

    func test_openFromIdentity_tamperedSeal_fails() throws {
        let identity = softwareIdentityKey()
        var sealed = try KeyWrap.sealToPublicKey(Data("name".utf8), under: identity.publicKey)

        sealed[sealed.count - 1] ^= 0xFF   // flip a tag byte

        XCTAssertThrowsError(try KeyWrap.openFromIdentity(sealed, with: identity))
    }
}

