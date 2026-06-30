import Foundation
import CryptoKit

/// Asymmetric key wrapping under a P-256 key (PROTOCOL.md §3 — the ECIES construction).
///
/// This is the extension-safe twin of `ios/MyClick/Crypto/KeyWrap.swift`. The app's `KeyWrap`
/// unwraps with an `IdentityKey` (the Secure-Enclave-backed identity key). The notification bridge
/// uses a DIFFERENT key — a fresh P-256 keypair in a shared keychain access group (the notification
/// keypair, ADR-0030) — and the NSE has that key's PRIVATE half as a plain
/// `P256.KeyAgreement.PrivateKey`, so this variant operates on the raw CryptoKit key types directly.
///
/// The construction is byte-identical to the app's KeyWrap so the same wire framing round-trips:
///
///   wrap(secret, under: P):
///     e ← fresh ephemeral P-256 keypair
///     z ← ECDH(e.private, P)
///     k ← HKDF-SHA256(z, salt, info, 32)
///     box ← AES-GCM.seal(secret.bytes, using: k)
///     wrap ← [u8 len][e.public x963][box.combined]
///
///   unwrap(wrap, with: priv):
///     split [len][e.public][box]
///     z ← ECDH(priv, e.public)
///     k ← HKDF-SHA256(z, salt, info, 32)
///     secret ← AES-GCM.open(box, using: k)
///
/// The app-side refresher wraps each Click's group key under the notification key's PUBLIC half with
/// `wrap(...)`; the NSE recovers it with `unwrap(...)` using the PRIVATE half read from the shared
/// keychain group. AES-GCM is authenticated, so a wrong key / tampered wrap THROWS rather than
/// yielding junk — the NSE turns that into a fail-safe generic notification.
public enum KeyWrap {
    public enum WrapError: Error, Equatable {
        case malformed
        case crypto
    }

    /// Domain-separation inputs for HKDF. These deliberately mirror the app's identity-key wrap so the
    /// primitive is the SAME established construction (no new cryptography); only the key changes.
    private static let hkdfSalt = Data("camera.myclick.identity-key-wrap.v1".utf8)
    private static let hkdfInfo = Data("ContentKeyWrap/GroupKeyWrap under identity key".utf8)

    /// Seal a symmetric key under a P-256 public key (the notification keypair's public half). Each
    /// call uses a fresh ephemeral keypair, so wrapping the same key twice yields different bytes.
    public static func wrap(_ secret: SymmetricKey, under recipient: P256.KeyAgreement.PublicKey) throws -> Data {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        let kek = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: hkdfSalt, sharedInfo: hkdfInfo, outputByteCount: 32)

        let box = try AES.GCM.seal(secret.withUnsafeBytes { Data($0) }, using: kek)
        guard let combined = box.combined else { throw WrapError.crypto }

        let ephPub = ephemeral.publicKey.x963Representation
        guard ephPub.count <= 0xFF else { throw WrapError.crypto }
        var out = Data()
        out.append(UInt8(ephPub.count))
        out.append(ephPub)
        out.append(combined)
        return out
    }

    /// Open a wrap with a P-256 private key (the notification keypair's private half, read from the
    /// shared keychain access group). The mirror of `wrap`.
    public static func unwrap(_ wrap: Data, with priv: P256.KeyAgreement.PrivateKey) throws -> SymmetricKey {
        guard let first = wrap.first else { throw WrapError.malformed }
        let ephLen = Int(first)
        let ephStart = wrap.index(after: wrap.startIndex)
        guard let ephEnd = wrap.index(ephStart, offsetBy: ephLen, limitedBy: wrap.endIndex),
              ephEnd < wrap.endIndex else {
            throw WrapError.malformed
        }
        let ephPubData = wrap[ephStart..<ephEnd]
        let boxData = wrap[ephEnd...]

        let ephemeralPublic: P256.KeyAgreement.PublicKey
        do {
            ephemeralPublic = try P256.KeyAgreement.PublicKey(x963Representation: ephPubData)
        } catch {
            throw WrapError.malformed
        }

        do {
            let shared = try priv.sharedSecretFromKeyAgreement(with: ephemeralPublic)
            let kek = shared.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: hkdfSalt, sharedInfo: hkdfInfo, outputByteCount: 32)
            let box = try AES.GCM.SealedBox(combined: Data(boxData))
            return SymmetricKey(data: try AES.GCM.open(box, using: kek))
        } catch {
            throw WrapError.crypto
        }
    }
}
