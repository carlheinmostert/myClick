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

    // MARK: - Private ECIES core — one definition of the construction

    /// Seal `payload` under `recipient`'s public key via ephemeral-ECDH → HKDF-SHA256 →
    /// AES-256-GCM. Wire format: `[u8 ephLen][ephPub x963][GCM combined box]`.
    private static func eciesSeal(
        _ payload: Data, under recipient: P256.KeyAgreement.PublicKey
    ) throws -> Data {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        let kek = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: hkdfSalt, sharedInfo: hkdfInfo, outputByteCount: 32)
        let box = try AES.GCM.seal(payload, using: kek)
        guard let combined = box.combined else { throw WrapError.crypto }
        let ephPub = ephemeral.publicKey.x963Representation
        guard ephPub.count <= 0xFF else { throw WrapError.crypto }
        var out = Data()
        out.append(UInt8(ephPub.count))
        out.append(ephPub)
        out.append(combined)
        return out
    }

    /// Open a blob produced by `eciesSeal` using `identity`'s private key. Returns the
    /// original payload bytes. Throws `malformed` on a bad wire frame and `crypto` on any
    /// ECDH or AES-GCM failure — never yields junk silently (AES-GCM is authenticated).
    private static func eciesOpen(_ sealed: Data, with identity: IdentityKey) throws -> Data {
        guard let first = sealed.first else { throw WrapError.malformed }
        let ephLen = Int(first)
        let ephStart = sealed.index(after: sealed.startIndex)
        guard let ephEnd = sealed.index(ephStart, offsetBy: ephLen, limitedBy: sealed.endIndex),
              ephEnd < sealed.endIndex else {
            throw WrapError.malformed
        }
        let ephPubData = sealed[ephStart..<ephEnd]
        let boxData = sealed[ephEnd...]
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
            return try AES.GCM.open(box, using: kek)
        } catch {
            throw WrapError.crypto
        }
    }

    // MARK: - Public API — thin wrappers over the shared ECIES core

    /// Seal a symmetric key under a P-256 public key. Each call uses a fresh ephemeral
    /// keypair, so wrapping the same key twice yields different bytes.
    static func wrap(_ secret: SymmetricKey, under recipient: P256.KeyAgreement.PublicKey) throws -> Data {
        try eciesSeal(secret.withUnsafeBytes { Data($0) }, under: recipient)
    }

    /// Seal arbitrary plaintext bytes under a P-256 public key — the SAME ECIES construction as
    /// `wrap`, only the payload is plaintext bytes instead of a symmetric key's raw bytes
    /// (PROTOCOL.md §3.3). Used by the server-blind member-name slice for the PENDING-member name:
    /// the joiner seals their display name to the inviter's identity public key so only the
    /// inviter/admin's Secure Enclave can read it before the group key is shared (design §3.3).
    ///
    /// The HKDF salt/info are the same domain-separation inputs as `wrap`, so a name wrap and
    /// a key wrap to the same recipient are mutually well-formed but carry different payloads —
    /// neither can be confused for the other on open (the opener decides what it expects:
    /// a `SymmetricKey` via `unwrap`, or plaintext via `openFromIdentity`).
    static func sealToPublicKey(_ plaintext: Data, under recipient: P256.KeyAgreement.PublicKey) throws -> Data {
        try eciesSeal(plaintext, under: recipient)
    }

    /// Open plaintext sealed with `sealToPublicKey` using the recipient's identity key (the private
    /// half performs the ECDH; on a Secure Enclave device the scalar never leaves the chip). The
    /// mirror of `unwrap`, returning the raw plaintext bytes instead of a `SymmetricKey`. AES-GCM is
    /// authenticated, so a wrong key / tampered ciphertext throws (`WrapError.crypto`) rather than
    /// yielding junk — the caller turns that into fail-closed.
    static func openFromIdentity(_ sealed: Data, with identity: IdentityKey) throws -> Data {
        try eciesOpen(sealed, with: identity)
    }

    /// Open a wrap with the identity key (the private half performs the ECDH; on a Secure
    /// Enclave device the scalar never leaves the chip).
    static func unwrap(_ wrap: Data, with identity: IdentityKey) throws -> SymmetricKey {
        SymmetricKey(data: try eciesOpen(wrap, with: identity))
    }
}
