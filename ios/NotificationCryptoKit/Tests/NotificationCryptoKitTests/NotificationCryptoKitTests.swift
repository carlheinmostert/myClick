import XCTest
import CryptoKit
@testable import NotificationCryptoKit

final class NotificationCryptoKitTests: XCTestCase {

    /// The whole bridge in miniature: wrap a group key under a notification PUBLIC key (app side),
    /// unwrap it with the PRIVATE key (NSE side), and confirm the round-tripped key opens a blob the
    /// original key sealed. This is the exact app→NSE handoff, minus the keychain + container I/O.
    func testKeyWrapRoundTripUnwrapsGroupKey() throws {
        let notifKey = P256.KeyAgreement.PrivateKey()
        let groupKey = SymmetricKey(size: .bits256)

        // App side: wrap the group key under the notification key's public half.
        let wrapped = try KeyWrap.wrap(groupKey, under: notifKey.publicKey)

        // NSE side: unwrap with the private half.
        let recovered = try KeyWrap.unwrap(wrapped, with: notifKey)

        // The recovered key must open what the original sealed (proves byte-identical key material).
        let plaintext = Data("an obscured jpeg".utf8)
        let ciphertext = try BlobCrypto.seal(plaintext, with: groupKey)
        let opened = try BlobCrypto.open(ciphertext, with: recovered)
        XCTAssertEqual(opened, plaintext)
    }

    /// A wrong private key must THROW (authenticated AEAD), never yield junk — the NSE turns this into a
    /// fail-safe generic notification.
    func testKeyWrapWrongKeyThrows() throws {
        let notifKey = P256.KeyAgreement.PrivateKey()
        let other = P256.KeyAgreement.PrivateKey()
        let groupKey = SymmetricKey(size: .bits256)
        let wrapped = try KeyWrap.wrap(groupKey, under: notifKey.publicKey)
        XCTAssertThrowsError(try KeyWrap.unwrap(wrapped, with: other))
    }

    /// The full streaming open path the NSE runs: unwrap a per-blob content key under the group key,
    /// then open the ciphertext — the same two `BlobCrypto` calls the live stream client uses.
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

    /// The cache file round-trips through Codable so the app's write and the NSE's read agree.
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
}
