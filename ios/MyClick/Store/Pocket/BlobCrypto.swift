import Foundation
import CryptoKit

/// AES-GCM sealing for blobs, and key-wrapping for per-item content keys.
/// GCM gives confidentiality + integrity: a wrong key or a tampered byte fails to open.
enum BlobCrypto {
    static func seal(_ plaintext: Data, with key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key)
        guard let combined = box.combined else { throw StoreError.crypto }
        return combined
    }

    static func open(_ ciphertext: Data, with key: SymmetricKey) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw StoreError.crypto
        }
    }

    /// Wrap a content key by sealing its raw bytes under the store key.
    static func wrap(_ contentKey: SymmetricKey, under storeKey: SymmetricKey) throws -> Data {
        try seal(contentKey.withUnsafeBytes { Data($0) }, with: storeKey)
    }

    static func unwrap(_ wrapped: Data, under storeKey: SymmetricKey) throws -> SymmetricKey {
        SymmetricKey(data: try open(wrapped, with: storeKey))
    }
}
