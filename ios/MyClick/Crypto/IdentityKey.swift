import Foundation
import CryptoKit
import Security

/// The account identity key — an ECC P-256 keypair (PROTOCOL.md §3.1 / §2).
///
/// The private half is generated in, and never leaves, the Secure Enclave on real
/// hardware; the public half is published to the server (`publish_identity_key`) and is
/// the root of the wrapping hierarchy (§3): its public half wraps this member's vault key
/// and each group key delivered to them, and its private half unwraps them.
///
/// `IdentityKey` is the in-memory handle: it can hand out its public key (to publish, and
/// as a wrap target) and can act as the private half of a key agreement to unwrap. The
/// private key material is held behind one of two backings:
///   * `.secureEnclave` — a non-extractable `SecureEnclave.P256.KeyAgreement.PrivateKey`
///     (real A14+ hardware). The key bytes never exist outside the Enclave; what persists
///     is the Enclave's opaque, device-bound key representation.
///   * `.software` — a plain `P256.KeyAgreement.PrivateKey`, used ONLY where the Secure
///     Enclave is absent (the iOS Simulator and pre-A14 hardware). This is the same
///     loud, explicit fallback branch `RosterCryptoKey` uses; it is never selected on
///     hardware that has an Enclave.
///
/// This is the EC keypair half of the hierarchy; the symmetric wrap construction that
/// turns "wrap under this public key" into bytes lives in `KeyWrap` (ECIES over P-256).
struct IdentityKey {
    enum Backing {
        case secureEnclave(SecureEnclave.P256.KeyAgreement.PrivateKey)
        case software(P256.KeyAgreement.PrivateKey)
    }

    let backing: Backing

    /// The published public key, in ANSI X9.63 representation (the form
    /// `P256.KeyAgreement.PublicKey(x963Representation:)` round-trips and the form sent to
    /// `publish_identity_key`). Public by construction; safe to expose (PROTOCOL.md §5.1).
    var publicKeyData: Data {
        switch backing {
        case .secureEnclave(let k): return k.publicKey.x963Representation
        case .software(let k): return k.publicKey.x963Representation
        }
    }

    /// The public key as a CryptoKit type, for use as a wrap target.
    var publicKey: P256.KeyAgreement.PublicKey {
        switch backing {
        case .secureEnclave(let k): return k.publicKey
        case .software(let k): return k.publicKey
        }
    }

    /// Perform the private-half key agreement against an ephemeral public key — the
    /// unwrap primitive. The private scalar never leaves the Enclave on the SE path; the
    /// Enclave performs the agreement and returns only the shared secret.
    func sharedSecret(with ephemeralPublicKey: P256.KeyAgreement.PublicKey) throws -> SharedSecret {
        switch backing {
        case .secureEnclave(let k): return try k.sharedSecretFromKeyAgreement(with: ephemeralPublicKey)
        case .software(let k): return try k.sharedSecretFromKeyAgreement(with: ephemeralPublicKey)
        }
    }
}
