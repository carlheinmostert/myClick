import Foundation
import CryptoKit

extension SymmetricKey {
    /// The raw key bytes. Used at the crypto boundary (wrapping, persistence, equality);
    /// never logged, never sent across the Storage Port in the clear.
    var rawBytes: Data { withUnsafeBytes { Data($0) } }
}
