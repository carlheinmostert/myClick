import Foundation
import CryptoKit

// MARK: - SHA-256 content hash

func sha256Hex(_ data: Data) -> String {
    let digest = SHA256.hash(data: data)
    return digest.compactMap { String(format: "%02x", $0) }.joined()
}
