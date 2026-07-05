import XCTest
import CryptoKit
@testable import NotificationCryptoKit

final class NotificationCryptoKitTests: XCTestCase {

    func testKeyWrapRoundTripUnwrapsGroupKey() throws {
        let notifKey = P256.KeyAgreement.PrivateKey()
        let groupKey = SymmetricKey(size: .bits256)

        let wrapped = try KeyWrap.wrap(groupKey, under: notifKey.publicKey)
        let recovered = try KeyWrap.unwrap(wrapped, with: notifKey)

        let plaintext = Data("an obscured jpeg".utf8)
        let ciphertext = try BlobCrypto.seal(plaintext, with: groupKey)
        let opened = try BlobCrypto.open(ciphertext, with: recovered)
        XCTAssertEqual(opened, plaintext)
    }

    func testKeyWrapWrongKeyThrows() throws {
        let notifKey = P256.KeyAgreement.PrivateKey()
        let other = P256.KeyAgreement.PrivateKey()
        let groupKey = SymmetricKey(size: .bits256)
        let wrapped = try KeyWrap.wrap(groupKey, under: notifKey.publicKey)
        XCTAssertThrowsError(try KeyWrap.unwrap(wrapped, with: other))
    }

    func testBlobContentKeyUnwrapAndOpen() throws {
        let groupKey = SymmetricKey(size: .bits256)
        let contentKey = SymmetricKey(size: .bits256)
        let jpeg = Data((0..<2048).map { UInt8($0 & 0xFF) })

        let ciphertext = try BlobCrypto.seal(jpeg, with: contentKey)
        let wrappedBlobKey = try BlobCrypto.wrap(contentKey, under: groupKey)

        let recoveredContentKey = try BlobCrypto.unwrap(wrappedBlobKey, under: groupKey)
        let opened = try BlobCrypto.open(ciphertext, with: recoveredContentKey)
        XCTAssertEqual(opened, jpeg)
    }

    func testNotifCacheFileCodableRoundTrip() throws {
        let entry = NotifCacheEntry(
            clickID: UUID(),
            groupKeyVersionID: UUID(),
            wrappedGroupKeyB64: Data("wrap".utf8).base64EncodedString(),
            clickNameCiphertextB64: Data("name".utf8).base64EncodedString())
        let file = NotifCacheFile(schemaVersion: 1, entries: [entry])
        let data = try JSONEncoder().encode(file)
        let decoded = try JSONDecoder().decode(NotifCacheFile.self, from: data)
        XCTAssertEqual(decoded, file)
        XCTAssertEqual(decoded.entries.first?.clickID, entry.clickID)
    }

    func testNotifCacheFileSupportsMultipleVersionsPerClick() throws {
        let clickID = UUID()
        let entries = [
            NotifCacheEntry(clickID: clickID, groupKeyVersionID: UUID(),
                            wrappedGroupKeyB64: "a", clickNameCiphertextB64: nil),
            NotifCacheEntry(clickID: clickID, groupKeyVersionID: UUID(),
                            wrappedGroupKeyB64: "b", clickNameCiphertextB64: nil),
        ]
        let file = NotifCacheFile(schemaVersion: 1, entries: entries)
        let decoded = try JSONDecoder().decode(NotifCacheFile.self, from: JSONEncoder().encode(file))
        XCTAssertEqual(decoded.entries.count, 2)
        XCTAssertEqual(Set(decoded.entries.map(\.clickID)), [clickID])
    }
}
