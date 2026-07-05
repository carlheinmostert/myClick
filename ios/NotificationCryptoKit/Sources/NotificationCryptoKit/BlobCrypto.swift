import Foundation
import CryptoKit

/// AES-GCM sealing for blobs, and key-wrapping for per-item content keys.
public enum BlobCrypto {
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

    public static func wrap(_ contentKey: SymmetricKey, under storeKey: SymmetricKey) throws -> Data {
        try seal(contentKey.withUnsafeBytes { Data($0) }, with: storeKey)
    }

    public static func unwrap(_ wrapped: Data, under storeKey: SymmetricKey) throws -> SymmetricKey {
        SymmetricKey(data: try open(wrapped, with: storeKey))
    }
}
