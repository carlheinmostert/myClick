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
            clickNameCiphertextB64: Data("name".utf8).base64EncodedString(),
            worldID: UUID())
        let file = NotifCacheFile(entries: [entry])
        let data = try JSONEncoder().encode(file)
        let decoded = try JSONDecoder().decode(NotifCacheFile.self, from: data)
        XCTAssertEqual(decoded, file)
        XCTAssertEqual(decoded.entries.first?.clickID, entry.clickID)
    }

    func testNotifCacheFileSupportsMultipleVersionsPerClick() throws {
        let clickID = UUID()
        let entries = [
            NotifCacheEntry(clickID: clickID, groupKeyVersionID: UUID(),
                            wrappedGroupKeyB64: "a", clickNameCiphertextB64: nil, worldID: UUID()),
            NotifCacheEntry(clickID: clickID, groupKeyVersionID: UUID(),
                            wrappedGroupKeyB64: "b", clickNameCiphertextB64: nil, worldID: UUID()),
        ]
        let file = NotifCacheFile(entries: entries)
        let decoded = try JSONDecoder().decode(NotifCacheFile.self, from: JSONEncoder().encode(file))
        XCTAssertEqual(decoded.entries.count, 2)
    }

    func testNotifCacheUpsertMergesWithoutDroppingOtherClicks() throws {
        let clickA = UUID()
        let clickB = UUID()
        let gkvA1 = UUID()
        let gkvB1 = UUID()
        let existing = [
            NotifCacheEntry(clickID: clickA, groupKeyVersionID: gkvA1,
                            wrappedGroupKeyB64: "a1", clickNameCiphertextB64: nil, worldID: UUID()),
        ]
        let initial = NotifCache.replaceAll(with: existing)
        XCTAssertTrue(initial.ok, initial.summary)

        let update = [
            NotifCacheEntry(clickID: clickB, groupKeyVersionID: gkvB1,
                            wrappedGroupKeyB64: "b1", clickNameCiphertextB64: nil, worldID: UUID()),
            NotifCacheEntry(clickID: clickA, groupKeyVersionID: gkvA1,
                            wrappedGroupKeyB64: "a1-updated", clickNameCiphertextB64: "name", worldID: UUID()),
        ]
        let upserted = NotifCache.upsertWithOutcome(update)
        XCTAssertTrue(upserted.ok, upserted.summary)
        XCTAssertEqual(upserted.expectedEntryCount, 2)
        XCTAssertEqual(upserted.readBackEntryCount, 2)

        let file = NotifCache.read()
        XCTAssertEqual(file.entries.count, 2)
        XCTAssertEqual(file.entries.first { $0.clickID == clickA }?.wrappedGroupKeyB64, "a1-updated")
        XCTAssertEqual(file.entries.first { $0.clickID == clickB }?.wrappedGroupKeyB64, "b1")
    }

    func testNotifCacheWrapProducesEncodableEntry() throws {
        let notifKey = P256.KeyAgreement.PrivateKey()
        let groupKey = SymmetricKey(size: .bits256)
        let wrapped = try KeyWrap.wrap(groupKey, under: notifKey.publicKey)
        let entry = NotifCacheEntry(
            clickID: UUID(),
            groupKeyVersionID: UUID(),
            wrappedGroupKeyB64: wrapped.base64EncodedString(),
            clickNameCiphertextB64: Data("cipher".utf8).base64EncodedString(),
            worldID: UUID())
        let encoded = try JSONEncoder().encode(NotifCacheFile(entries: [entry]))
        XCTAssertFalse(encoded.isEmpty)
        let decoded = try JSONDecoder().decode(NotifCacheFile.self, from: encoded)
        XCTAssertEqual(decoded.entries.first?.wrappedGroupKeyB64, entry.wrappedGroupKeyB64)
    }

    func testLiveActivityClickNameCacheRoundTrip() {
        let clickID = UUID()
        XCTAssertNil(LiveActivityClickNameCache.name(for: clickID))
        XCTAssertTrue(LiveActivityClickNameCache.remember(clickID: clickID, name: "Greenfield 3B"))
        XCTAssertEqual(LiveActivityClickNameCache.name(for: clickID), "Greenfield 3B")
        XCTAssertTrue(LiveActivityClickNameCache.rememberAll([clickID: "Renamed Click"]))
        XCTAssertEqual(LiveActivityClickNameCache.name(for: clickID), "Renamed Click")
    }

    func testLiveActivityRecentBlobCacheNewestFirstContract() {
        let clickID = UUID()
        let oldest = UUID().uuidString
        let middle = UUID().uuidString
        let newest = UUID().uuidString

        _ = LiveActivityRecentBlobCache.replace(blobIDs: [oldest], for: clickID, maxCount: 4)
        _ = LiveActivityRecentBlobCache.prepend(blobID: middle, for: clickID, maxCount: 4)
        let list = LiveActivityRecentBlobCache.prepend(blobID: newest, for: clickID, maxCount: 4)

        XCTAssertEqual(list, [newest, middle, oldest], LiveActivityRecentBlobCache.newestFirstContract)
        XCTAssertEqual(LiveActivityRecentBlobCache.recentBlobIDs(for: clickID), list)
        XCTAssertEqual(LiveActivityRecentBlobCache.loadAllByClick()[clickID], list)
    }
}
