import Foundation
import CryptoKit

/// Asymmetric key wrapping under a P-256 key (PROTOCOL.md §3 — the ECIES construction).
///
/// Extension-safe twin of the app's identity-key `KeyWrap`. The notification bridge uses a fresh
/// P-256 keypair in a shared keychain access group (ADR-0030); the NSE unwraps with that key's
/// private half as a plain `P256.KeyAgreement.PrivateKey`.
public enum KeyWrap {
    public enum WrapError: Error, Equatable {
        case malformed
        case crypto
    }

    private static let hkdfSalt = Data("camera.myclick.identity-key-wrap.v1".utf8)
    private static let hkdfInfo = Data("ContentKeyWrap/GroupKeyWrap under identity key".utf8)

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
