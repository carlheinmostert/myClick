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

    /// Maximum ephemeral public-key length that the one-byte length prefix in the wire frame can
    /// encode. A P-256 x9.63 public key is 65 bytes, comfortably under this; the guard is a
    /// belt-and-braces check so a malformed key can never silently truncate the frame.
    private static let maxEphemeralKeyLength = 0xFF

    // MARK: - Shared ECIES primitives (the ONE implementation, issues #522 / #548)

    /// The single ECIES seal: ephemeral P-256 keypair → ECDH → HKDF-SHA256 → AES-256-GCM, framed as
    /// `[u8 ephemeralPublicKeyLength][ephemeralPublicKey x963][AES-GCM combined box]`. Both `wrap`
    /// (symmetric key) and `sealToPublicKey` (arbitrary plaintext) call this — the construction lives
    /// here exactly once, so a parameter change (HKDF salt/info, nonce, framing) can never diverge
    /// between the two entry points (#522/#548).
    private static func eciesSeal(_ plaintext: Data, under recipient: P256.KeyAgreement.PublicKey) throws -> Data {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        let kek = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: hkdfSalt, sharedInfo: hkdfInfo, outputByteCount: 32)

        let box = try AES.GCM.seal(plaintext, using: kek)
        guard let combined = box.combined else { throw WrapError.crypto }

        let ephPub = ephemeral.publicKey.x963Representation
        guard ephPub.count <= maxEphemeralKeyLength else { throw WrapError.crypto }
        var out = Data()
        out.append(UInt8(ephPub.count))
        out.append(ephPub)
        out.append(combined)
        return out
    }

    /// The single ECIES open: parse the `[len][ephemeral x963][GCM combined]` frame, derive the same
    /// shared secret via the identity key's private half, HKDF, and AES-256-GCM open. Both `unwrap`
    /// (→ `SymmetricKey`) and `openFromIdentity` (→ `Data`) call this and only differ in how they wrap
    /// the returned plaintext, so the frame-parsing + open logic exists exactly once (#522/#548).
    /// AES-GCM is authenticated, so a wrong key / tampered ciphertext throws `WrapError.crypto`.
    private static func eciesOpen(_ wrap: Data, with identity: IdentityKey) throws -> Data {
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
            return try AES.GCM.open(box, using: kek)
        } catch {
            throw WrapError.crypto
        }
    }

    /// Seal a symmetric key under a P-256 public key. Each call uses a fresh ephemeral
    /// keypair, so wrapping the same key twice yields different bytes.
    static func wrap(_ secret: SymmetricKey, under recipient: P256.KeyAgreement.PublicKey) throws -> Data {
        // Materialise the key bytes only transiently, scrub them the instant the seal returns so the
        // cleartext group/vault key does not linger unzeroed on the heap (issue #610).
        var plaintext = secret.withUnsafeBytes { Data($0) }
        defer { plaintext.zeroize() }
        return try eciesSeal(plaintext, under: recipient)
    }

    // MARK: - Sealing arbitrary plaintext to a public key (ECIES to-pubkey)

    /// Seal arbitrary plaintext bytes under a P-256 public key — the SAME ECIES construction as
    /// `wrap`, only the payload is plaintext bytes instead of a symmetric key's raw bytes
    /// (PROTOCOL.md §3.3). Used by the server-blind member-name slice for the PENDING-member name:
    /// the joiner seals their display name to the inviter's identity public key so only the
    /// inviter/admin's Secure Enclave can read it before the group key is shared (design §3.3).
    ///
    /// **No new cryptography.** `wrap`/`unwrap` already perform ephemeral-ECDH → HKDF-SHA256 →
    /// AES-256-GCM and frame `[len][ephemeral x963][GCM combined]`; this is the byte-identical
    /// construction with `plaintext` in the AEAD instead of `secret.bytes`. The only reason it is a
    /// separate entry point is that `wrap` is typed to take a `SymmetricKey` (a 32-byte key), while a
    /// name is variable-length plaintext. The HKDF salt/info are the same domain-separation inputs,
    /// so a name wrap and a key wrap to the same recipient are mutually well-formed but carry
    /// different payloads — neither can be confused for the other on open (the opener decides what it
    /// expects: a `SymmetricKey` via `unwrap`, or plaintext via `openFromIdentity`).
    static func sealToPublicKey(_ plaintext: Data, under recipient: P256.KeyAgreement.PublicKey) throws -> Data {
        // The payload is already plaintext `Data` (a display name), so no key-byte materialisation is
        // needed here — just the one shared ECIES seal (#522/#548).
        try eciesSeal(plaintext, under: recipient)
    }

    /// Open plaintext sealed with `sealToPublicKey` using the recipient's identity key (the private
    /// half performs the ECDH; on a Secure Enclave device the scalar never leaves the chip). The
    /// mirror of `unwrap`, returning the raw plaintext bytes instead of a `SymmetricKey`. AES-GCM is
    /// authenticated, so a wrong key / tampered ciphertext throws (`WrapError.crypto`) rather than
    /// yielding junk — the caller turns that into fail-closed.
    static func openFromIdentity(_ wrap: Data, with identity: IdentityKey) throws -> Data {
        // Arbitrary-plaintext open — return the recovered bytes directly (#522/#548).
        try eciesOpen(wrap, with: identity)
    }

    /// Open a wrap with the identity key (the private half performs the ECDH; on a Secure
    /// Enclave device the scalar never leaves the chip).
    static func unwrap(_ wrap: Data, with identity: IdentityKey) throws -> SymmetricKey {
        // Recover the key bytes via the shared ECIES open, build the `SymmetricKey`, then scrub the
        // transient plaintext copy so the recovered cleartext key does not linger unzeroed (#610).
        var plaintext = try eciesOpen(wrap, with: identity)
        defer { plaintext.zeroize() }
        return SymmetricKey(data: plaintext)
    }
}
