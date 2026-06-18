import Foundation
import CryptoKit

/// Asymmetric key wrapping under a P-256 identity key (PROTOCOL.md §3).
///
/// The key hierarchy requires that the identity key's **public** half can wrap a symmetric
/// key (the vault key, and — in Slice 4 — a group key delivered to a member), such that
/// only the holder of the matching **private** half (in the Secure Enclave) can unwrap it.
/// CryptoKit has no native "seal under an EC public key", so this is the standard ECIES
/// construction over P-256:
///
///   wrap(secret, under: P):
///     e ← fresh ephemeral P-256 keypair
///     z ← ECDH(e.private, P)                       (shared secret)
///     k ← HKDF-SHA256(z, salt, info, 32)           (AES-256 key-encryption key)
///     box ← AES-GCM.seal(secret.bytes, using: k)
///     wrap ← e.public.x963 ‖ box.combined
///
///   unwrap(wrap, with: identity):
///     split wrap into e.public ‖ box
///     z ← ECDH(identity.private, e.public)         (same shared secret; Enclave-side on HW)
///     k ← HKDF-SHA256(z, salt, info, 32)
///     secret ← AES-GCM.open(box, using: k)
///
/// The ECDH → HKDF-SHA256 → AES-GCM chain mirrors the construction already shipped in
/// `RosterCryptoKey` (SE wrapping), so this introduces **no new cryptographic primitive** —
/// it applies the established one to the ephemeral-static ECIES case.
///
/// > **PROTOCOL.md is silent on the exact wire format** (the framing of ephemeral key +
/// > box, the HKDF salt/info) for the §3 asymmetric wrap. The *primitives* (P-256, AES-256,
/// > the wrap-under-public-key requirement) are fixed by §2/§3.1; the byte-level framing
/// > below is an implementation choice that is self-describing on-device and does not cross
/// > the Storage Port as anything but an opaque blob. If a future protocol revision pins a
/// > canonical wrap format (or HPKE, RFC 9180), this is the single place to change.
enum KeyWrap {
    enum WrapError: Error, Equatable {
        case malformed
        case crypto
    }

    /// Domain-separation inputs for HKDF. Distinct from the device-store and roster
    /// wrap-key derivations so the same shared secret can never collide across subsystems.
    private static let hkdfSalt = Data("camera.myclick.identity-key-wrap.v1".utf8)
    private static let hkdfInfo = Data("ContentKeyWrap/GroupKeyWrap under identity key".utf8)

    /// Seal a symmetric key under a P-256 public key. Each call uses a fresh ephemeral
    /// keypair, so wrapping the same key twice yields different bytes.
    static func wrap(_ secret: SymmetricKey, under recipient: P256.KeyAgreement.PublicKey) throws -> Data {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        let kek = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: hkdfSalt, sharedInfo: hkdfInfo, outputByteCount: 32)

        let box = try AES.GCM.seal(secret.withUnsafeBytes { Data($0) }, using: kek)
        guard let combined = box.combined else { throw WrapError.crypto }

        // wrap := [u8 ephemeralPublicKeyLength][ephemeralPublicKey x963][AES-GCM combined box]
        let ephPub = ephemeral.publicKey.x963Representation
        guard ephPub.count <= 0xFF else { throw WrapError.crypto }
        var out = Data()
        out.append(UInt8(ephPub.count))
        out.append(ephPub)
        out.append(combined)
        return out
    }

    /// Open a wrap with the identity key (the private half performs the ECDH; on a Secure
    /// Enclave device the scalar never leaves the chip).
    static func unwrap(_ wrap: Data, with identity: IdentityKey) throws -> SymmetricKey {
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
            let shared = try identity.sharedSecret(with: ephemeralPublic)
            let kek = shared.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: hkdfSalt, sharedInfo: hkdfInfo, outputByteCount: 32)
            let box = try AES.GCM.SealedBox(combined: Data(boxData))
            return SymmetricKey(data: try AES.GCM.open(box, using: kek))
        } catch {
            throw WrapError.crypto
        }
    }
}
