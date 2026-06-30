import Foundation
import CryptoKit

/// AES-GCM sealing for blobs, and key-wrapping for per-item content keys.
/// GCM gives confidentiality + integrity: a wrong key or a tampered byte fails to open.
///
/// This is a faithful copy of `ios/MyClick/Store/Pocket/BlobCrypto.swift` so the app and the
/// Notification Service Extension run BYTE-IDENTICAL crypto on the streaming byte plane (ADR-0030).
/// The NSE only ever needs `open`/`unwrap` (it decrypts a received blob), but `seal`/`wrap` are kept
/// for parity and so the shared package is a drop-in for any future extension-side need.
public enum BlobCrypto {
    /// A wrong key / tampered ciphertext surfaces as this loud error (never junk bytes).
    public enum CryptoError: Error, Equatable { case crypto }

    public static func seal(_ plaintext: Data, with key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key)
        guard let combined = box.combined else { throw CryptoError.crypto }
        return combined
    }

    public static func open(_ ciphertext: Data, with key: SymmetricKey) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw CryptoError.crypto
        }
    }

    /// Wrap a content key by sealing its raw bytes under the store key.
    public static func wrap(_ contentKey: SymmetricKey, under storeKey: SymmetricKey) throws -> Data {
        try seal(contentKey.withUnsafeBytes { Data($0) }, with: storeKey)
    }

    public static func unwrap(_ wrapped: Data, under storeKey: SymmetricKey) throws -> SymmetricKey {
        SymmetricKey(data: try open(wrapped, with: storeKey))
    }
}
