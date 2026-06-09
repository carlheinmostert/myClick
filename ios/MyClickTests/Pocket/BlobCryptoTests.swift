import XCTest
import CryptoKit
@testable import MyClick

final class BlobCryptoTests: XCTestCase {
    func test_sealThenOpen_roundTrips() throws {
        let key = SymmetricKey(size: .bits256)
        let plaintext = Data("a child's face".utf8)
        let sealed = try BlobCrypto.seal(plaintext, with: key)
        XCTAssertNotEqual(sealed, plaintext)                 // it is actually encrypted
        XCTAssertEqual(try BlobCrypto.open(sealed, with: key), plaintext)
    }

    func test_open_withWrongKey_throws() throws {
        let sealed = try BlobCrypto.seal(Data([1, 2, 3]), with: SymmetricKey(size: .bits256))
        XCTAssertThrowsError(try BlobCrypto.open(sealed, with: SymmetricKey(size: .bits256)))
    }

    func test_open_tamperedCiphertext_throws() throws {
        let key = SymmetricKey(size: .bits256)
        var sealed = try BlobCrypto.seal(Data([1, 2, 3, 4]), with: key)
        sealed[sealed.count - 1] ^= 0xFF                     // flip a tag byte
        XCTAssertThrowsError(try BlobCrypto.open(sealed, with: key))
    }

    func test_wrapThenUnwrap_recoversContentKey() throws {
        let storeKey = SymmetricKey(size: .bits256)
        let contentKey = SymmetricKey(size: .bits256)
        let wrapped = try BlobCrypto.wrap(contentKey, under: storeKey)
        let unwrapped = try BlobCrypto.unwrap(wrapped, under: storeKey)
        XCTAssertEqual(unwrapped.withUnsafeBytes { Data($0) },
                       contentKey.withUnsafeBytes { Data($0) })
    }
}
