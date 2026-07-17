import XCTest
import CryptoKit
@testable import MyClick

/// The `displayAspect: Double?` field on `DisplayCacheRecord` — a DISPLAY DERIVATION the bytes author (a
/// decrypt recovers the photo's shape), so PROTOCOL.md §8.22 keeps it on the §8.10 display cache rather than
/// relocating it to the user-state store. (The love / hide / dwell that used to live here have MOVED to
/// `StreamUserStateStore`; see `StreamUserStateStoreTests`.) Verifies the aspect persists, reads back, rides
/// inside the encrypted sidecar, and is crypto-shredded with the record.
@MainActor
final class DisplayCacheViewTimeTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("displaycache-aspect-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore() throws -> StreamDisplayCacheStore {
        try StreamDisplayCacheStore(directory: dir, keyProvider: key)
    }
    private func bytes(_ seed: UInt8, _ count: Int = 64) -> Data { Data(repeating: seed, count: count) }
    private func metaURL(_ id: BlobID) -> URL { dir.appendingPathComponent("\(id).meta.enc") }
    private func displayURL(_ id: BlobID) -> URL { dir.appendingPathComponent("\(id).display.enc") }

    // MARK: True-aspect crop-relax — the `displayAspect: Double?` field STAYS on §8.10 (set / persist / shred)

    func test_freshlyCachedRecord_hasNilDisplayAspect() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x71), expiresAt: nil, version: 0)
        XCTAssertNil(store.displayAspect(id), "a newly cached photo has NO recorded aspect (nil = not yet known)")
    }

    func test_setDisplayAspect_persistsAndReadsBack() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x72), expiresAt: nil, version: 0)
        try store.setDisplayAspect(id, 0.75)   // a 3:4 portrait (w/h = 0.75)
        XCTAssertEqual(store.displayAspect(id) ?? 0, 0.75, accuracy: 1e-9, "the aspect persists + reads back")
        try store.setDisplayAspect(id, 1.5)    // re-record a 3:2 landscape
        XCTAssertEqual(store.displayAspect(id) ?? 0, 1.5, accuracy: 1e-9, "re-recording overwrites the aspect")
    }

    func test_setDisplayAspect_uncachedPhotoIsSkipped() throws {
        let store = try makeStore()
        // No sidecar yet — the aspect rides the display record's lifecycle, so a set on an uncached blob is a no-op.
        XCTAssertNoThrow(try store.setDisplayAspect(UUID(), 1.0))
        XCTAssertNil(store.displayAspect(UUID()))
    }

    func test_setDisplayAspect_ignoresNonPositiveOrNonFinite() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x73), expiresAt: nil, version: 0)
        try store.setDisplayAspect(id, 0)
        try store.setDisplayAspect(id, -2)
        try store.setDisplayAspect(id, .infinity)
        try store.setDisplayAspect(id, .nan)
        XCTAssertNil(store.displayAspect(id), "a degenerate aspect is ignored — the field stays nil")
    }

    func test_displayAspects_returnsOnlyRecordedAspects() throws {
        let store = try makeStore()
        let a = UUID(), b = UUID(), c = UUID()
        for id in [a, b, c] { try store.store(blobID: id, displayJPEG: bytes(0x74), expiresAt: nil, version: 0) }
        try store.setDisplayAspect(a, 0.75)
        try store.setDisplayAspect(b, 1.5)
        // c has no aspect recorded.
        let aspects = store.displayAspects()
        XCTAssertEqual(aspects[a] ?? 0, 0.75, accuracy: 1e-9)
        XCTAssertEqual(aspects[b] ?? 0, 1.5, accuracy: 1e-9)
        XCTAssertNil(aspects[c], "a photo with no recorded aspect is absent from the map")
    }

    func test_displayAspect_survivesAcrossStoreInstances() throws {
        let id = UUID()
        do {
            let store = try makeStore()
            try store.store(blobID: id, displayJPEG: bytes(0x75), expiresAt: nil, version: 0)
            try store.setDisplayAspect(id, 0.5625)   // 9:16 portrait
        }
        let reopened = try makeStore()
        XCTAssertEqual(reopened.displayAspect(id) ?? 0, 0.5625, accuracy: 1e-9,
                       "the aspect is durable on disk (true-aspect on first paint across relaunch)")
    }

    func test_setDisplayAspect_doesNotChangeDisplayBytesOrVersion() throws {
        let store = try makeStore()
        let id = UUID()
        let payload = bytes(0x76, 128)
        try store.store(blobID: id, displayJPEG: payload, expiresAt: nil, version: 9)
        try store.setDisplayAspect(id, 1.5)
        XCTAssertEqual(try store.read(id), payload, "the aspect re-seal leaves the display bytes byte-identical")
        XCTAssertTrue(store.has(id, version: 9), "the aspect re-seal leaves the version fingerprint intact")
    }

    func test_shred_dropsDisplayAspectWithTheRecord() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x77), expiresAt: nil, version: 0)
        try store.setDisplayAspect(id, 1.3333)
        try store.shred(id)
        XCTAssertNil(store.displayAspect(id), "a shredded photo's aspect is gone (crypto-shredded with the record)")
        XCTAssertNil(store.displayAspects()[id], "the shredded photo is absent from the aspects map")
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL(id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: displayURL(id).path))
    }

    func test_oldSidecarWithoutDisplayAspect_decodesAsNil() throws {
        // A sidecar predating the `displayAspect` field decodes as nil (aspect not yet known), not a failure.
        // It may also carry the pre-§8.22 `viewTime` / `favourite` keys on disk — those are simply IGNORED by
        // the display-cache decoder now (a clean break: their marks do not migrate to the user-state store).
        let id = UUID()
        let storeKey = try key.storeKey()
        let legacy: [String: Any] = [
            "blobID": id.uuidString,
            "wrappedContentKey": Data([0x00]).base64EncodedString(),
            "displayBlob": "\(id).display.enc",
            "cachedAt": 0,
            "expiresAt": Date().addingTimeInterval(3600).timeIntervalSinceReferenceDate,
            "lastReadAt": 0,
            "version": 3,
            "viewTime": 5.0,
            "favourite": true
            // NOTE: no "displayAspect" key.
        ]
        let plaintext = try JSONSerialization.data(withJSONObject: legacy)
        let sealed = try BlobCrypto.seal(plaintext, with: storeKey)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try sealed.write(to: metaURL(id))
        let store = try makeStore()
        XCTAssertNil(store.displayAspect(id), "a sidecar predating displayAspect decodes as nil (aspect unknown)")
        XCTAssertNil(store.displayAspects()[id], "no aspect recorded for a legacy sidecar")
    }
}
