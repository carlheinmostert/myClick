import Foundation
import CryptoKit

extension SymmetricKey {
    /// The raw key bytes. Used at the crypto boundary (wrapping, persistence, equality);
    /// never logged, never sent across the Storage Port in the clear.
    ///
    /// NOTE: this materialises an independent `Data` copy of the key that CryptoKit does NOT zero on
    /// release (unlike `SymmetricKey`'s own storage). Prefer `withRawBytes` where the bytes are only
    /// needed transiently inside a closure; where a `Data` is genuinely required (e.g. `SecItemAdd`),
    /// scrub it with `Data.zeroize()` the moment it is no longer needed (issue #610).
    var rawBytes: Data { withUnsafeBytes { Data($0) } }

    /// Expose the raw key bytes ONLY for the duration of `body`, without materialising a persistent
    /// `Data` copy that outlives the call and lingers unzeroed on the heap. This is the preferred
    /// accessor at the crypto boundary; it forwards `SymmetricKey`'s own `withUnsafeBytes` so the key
    /// bytes are never copied into an untracked allocation (issue #610).
    func withRawBytes<T>(_ body: (UnsafeRawBufferPointer) throws -> T) rethrows -> T {
        try withUnsafeBytes(body)
    }
}

extension Data {
    /// Overwrite the receiver's bytes with zeroes in place. Used to scrub transient plaintext key
    /// material / biometric bytes from the heap the moment they are no longer needed, honouring the
    /// architecture invariant that sensitive bytes are zeroed after use (issue #610). Uses `memset_s`,
    /// which the compiler may not elide as a dead store.
    mutating func zeroize() {
        withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress, raw.count > 0 else { return }
            memset_s(base, raw.count, 0, raw.count)
        }
    }
}
