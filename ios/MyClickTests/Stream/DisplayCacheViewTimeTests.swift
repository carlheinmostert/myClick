import XCTest
import CryptoKit
@testable import MyClick

/// Slice C — the `viewTime: Double` per-photo field on `DisplayCacheRecord` (ADR-0022 §4). Verifies it
/// persists, accumulates, is read back, rides INSIDE the encrypted sidecar (on-device only), and is
/// crypto-shredded WITH the record. Mirrors `StreamDisplayCacheStoreTests`' setup.
@MainActor
final class DisplayCacheViewTimeTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("displaycache-vt-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore() throws -> StreamDisplayCacheStore {
        try StreamDisplayCacheStore(directory: dir, keyProvider: key)
    }
    private func bytes(_ seed: UInt8, _ count: Int = 64) -> Data { Data(repeating: seed, count: count) }
    private func metaURL(_ id: BlobID) -> URL { dir.appendingPathComponent("\(id).meta.enc") }
    private func displayURL(_ id: BlobID) -> URL { dir.appendingPathComponent("\(id).display.enc") }

    // MARK: default + persistence

    func test_freshlyCachedRecord_hasZeroViewTime() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x01), expiresAt: nil, version: 0)
        XCTAssertEqual(store.viewTime(id), 0, "a newly cached photo starts at 0 ViewTime")
    }

    func test_addViewTime_accumulates() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x02), expiresAt: nil, version: 0)
        try store.addViewTime(id, delta: 1.5)
        XCTAssertEqual(store.viewTime(id), 1.5, accuracy: 1e-9)
        // Accumulates (each flush ADDS), never overwrites.
        try store.addViewTime(id, delta: 2.25)
        XCTAssertEqual(store.viewTime(id), 3.75, accuracy: 1e-9, "ViewTime accumulates across flushes")
    }

    func test_addViewTime_nonPositiveIsNoOp() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x03), expiresAt: nil, version: 0)
        try store.addViewTime(id, delta: 0)
        try store.addViewTime(id, delta: -5)
        XCTAssertEqual(store.viewTime(id), 0, "a non-positive delta accrues nothing")
    }

    func test_addViewTime_uncachedPhotoIsSkipped() throws {
        let store = try makeStore()
        // No sidecar for this id — ViewTime has nothing to attach to and is simply dropped (no throw).
        XCTAssertNoThrow(try store.addViewTime(UUID(), delta: 3))
    }

    func test_viewTimes_returnsAllCachedEntries() throws {
        let store = try makeStore()
        let a = UUID(), b = UUID(), c = UUID()
        try store.store(blobID: a, displayJPEG: bytes(0x0A), expiresAt: nil, version: 0)
        try store.store(blobID: b, displayJPEG: bytes(0x0B), expiresAt: nil, version: 0)
        try store.store(blobID: c, displayJPEG: bytes(0x0C), expiresAt: nil, version: 0)
        try store.addViewTime(a, delta: 4)
        try store.addViewTime(b, delta: 1)
        let all = store.viewTimes()
        XCTAssertEqual(all[a], 4)
        XCTAssertEqual(all[b], 1)
        XCTAssertEqual(all[c], 0, "an unviewed cached photo is present at 0")
    }

    // MARK: ViewTime survives a fresh store over the same dir (durable on disk)

    func test_viewTime_survivesAcrossStoreInstances() throws {
        let id = UUID()
        do {
            let store = try makeStore()
            try store.store(blobID: id, displayJPEG: bytes(0x04), expiresAt: nil, version: 0)
            try store.addViewTime(id, delta: 7.5)
        }
        // A new store over the same directory + key reads the persisted ViewTime back.
        let reopened = try makeStore()
        XCTAssertEqual(reopened.viewTime(id), 7.5, accuracy: 1e-9, "ViewTime is durable on disk")
    }

    // MARK: ViewTime does NOT disturb the display read recency / version

    func test_addViewTime_doesNotChangeDisplayBytesOrVersion() throws {
        let store = try makeStore()
        let id = UUID()
        let payload = bytes(0x55, 128)
        try store.store(blobID: id, displayJPEG: payload, expiresAt: nil, version: 9)
        try store.addViewTime(id, delta: 3)
        // The display bytes still read byte-identical, and the version fingerprint is intact.
        XCTAssertEqual(try store.read(id), payload)
        XCTAssertTrue(store.has(id, version: 9), "ViewTime accrual leaves the version fingerprint intact")
    }

    // MARK: crypto-shred drops ViewTime with the record (ADR-0022 §4)

    func test_shred_dropsViewTimeWithTheRecord() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x06), expiresAt: nil, version: 0)
        try store.addViewTime(id, delta: 12)
        XCTAssertEqual(store.viewTime(id), 12)
        try store.shred(id)
        // The sidecar carrying ViewTime is gone — the field is crypto-shredded with the record.
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL(id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: displayURL(id).path))
        XCTAssertEqual(store.viewTime(id), 0, "a shredded photo reads back as never-viewed")
        XCTAssertNil(store.viewTimes()[id], "the shredded photo is absent from the ViewTime map")
    }

    func test_reconcileExpiry_dropsViewTime() throws {
        let store = try makeStore()
        let id = UUID()
        let past = Date().addingTimeInterval(-60)
        try store.store(blobID: id, displayJPEG: bytes(0x07), expiresAt: past, version: 0)
        try store.addViewTime(id, delta: 5)
        // A reconcile at now sweeps the expired entry (and its ViewTime) via the crypto-shred path.
        try store.reconcile(liveBlobIDs: [], now: Date())
        XCTAssertEqual(store.viewTime(id), 0, "an expired entry's ViewTime is shredded with it")
    }

    // MARK: Item 4 — dev-only resetAllViewTimes zeroes every record in place (no shred, bytes intact)

    func test_resetAllViewTimes_zeroesEveryRecord_keepingDisplayBytes() throws {
        let store = try makeStore()
        let a = UUID(), b = UUID(), c = UUID()
        let payloadA = bytes(0x11, 96)
        try store.store(blobID: a, displayJPEG: payloadA, expiresAt: nil, version: 5)
        try store.store(blobID: b, displayJPEG: bytes(0x12), expiresAt: nil, version: 0)
        try store.store(blobID: c, displayJPEG: bytes(0x13), expiresAt: nil, version: 0)
        try store.addViewTime(a, delta: 8)
        try store.addViewTime(b, delta: 3)
        // c stays at 0 — it must NOT be counted as zeroed (only non-zero records are touched).

        let zeroed = try store.resetAllViewTimes()
        XCTAssertEqual(zeroed, 2, "only the two records with non-zero ViewTime were zeroed")
        XCTAssertEqual(store.viewTime(a), 0)
        XCTAssertEqual(store.viewTime(b), 0)
        XCTAssertEqual(store.viewTime(c), 0)
        // The display bytes + version fingerprint are untouched — reset is ViewTime-only.
        XCTAssertEqual(try store.read(a), payloadA, "reset leaves the display bytes byte-identical")
        XCTAssertTrue(store.has(a, version: 5), "reset leaves the version fingerprint intact")
        // The records still exist (NOT shredded) — both files remain on disk.
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaURL(a).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: displayURL(a).path))
    }

    func test_resetAllViewTimes_emptyCache_returnsZero() throws {
        let store = try makeStore()
        XCTAssertEqual(try store.resetAllViewTimes(), 0, "an empty cache zeroes nothing")
    }

    // MARK: backward-compat — a sidecar written WITHOUT the field decodes as 0

    func test_oldSidecarWithoutViewTime_decodesAsZero() throws {
        // Hand-seal a DisplayCacheRecord-shaped JSON that OMITS `viewTime` (an older app version's sidecar)
        // and confirm the decoder defaults it to 0 rather than failing.
        let id = UUID()
        let storeKey = try key.storeKey()
        let legacy: [String: Any] = [
            "blobID": id.uuidString,
            "wrappedContentKey": Data([0x00]).base64EncodedString(),
            "displayBlob": "\(id).display.enc",
            "cachedAt": 0,
            "expiresAt": Date().addingTimeInterval(3600).timeIntervalSinceReferenceDate,
            "lastReadAt": 0,
            "version": 3
            // NOTE: no "viewTime" key.
        ]
        let plaintext = try JSONSerialization.data(withJSONObject: legacy)
        let sealed = try BlobCrypto.seal(plaintext, with: storeKey)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try sealed.write(to: metaURL(id))
        let store = try makeStore()
        XCTAssertEqual(store.viewTime(id), 0, "a sidecar predating the viewTime field decodes as 0")
    }

    // MARK: Heart Slice A — the `favourite: Bool?` tri-state on DisplayCacheRecord (set / persist / shred)

    func test_freshlyCachedRecord_hasNilFavourite() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x21), expiresAt: nil, version: 0)
        XCTAssertNil(store.favourite(id), "a newly cached photo has NO explicit favourite choice (nil = auto)")
    }

    func test_setFavourite_triState_setsTrueFalseNil() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x22), expiresAt: nil, version: 0)
        try store.setFavourite(id, true)
        XCTAssertEqual(store.favourite(id), true, "explicitly hearted")
        try store.setFavourite(id, false)
        XCTAssertEqual(store.favourite(id), false, "explicitly un-hearted (overrides an auto-full)")
        try store.setFavourite(id, nil)
        XCTAssertNil(store.favourite(id), "cleared back to auto (nil)")
    }

    func test_setFavourite_uncachedPhotoIsSkipped() throws {
        let store = try makeStore()
        // No sidecar — the heart rides the record's lifecycle, so there's nothing to attach to (no throw).
        XCTAssertNoThrow(try store.setFavourite(UUID(), true))
        XCTAssertNil(store.favourite(UUID()))
    }

    func test_setFavourite_requireCached_throwsWhenUncached() throws {
        let store = try makeStore()
        let id = UUID()
        XCTAssertThrowsError(try store.setFavourite(id, true, requireCached: true)) { error in
            guard case StreamDisplayCacheStoreError.sidecarNotCached(let blobID) = error else {
                return XCTFail("expected sidecarNotCached, got \(error)")
            }
            XCTAssertEqual(blobID, id)
        }
    }

    func test_setHiddenFromStream_requireCached_throwsWhenUncached() throws {
        let store = try makeStore()
        let id = UUID()
        XCTAssertThrowsError(try store.setHiddenFromStream(id, true, requireCached: true)) { error in
            guard case StreamDisplayCacheStoreError.sidecarNotCached(let blobID) = error else {
                return XCTFail("expected sidecarNotCached, got \(error)")
            }
            XCTAssertEqual(blobID, id)
        }
    }

    func test_favourites_returnsOnlyExplicitChoices() throws {
        let store = try makeStore()
        let a = UUID(), b = UUID(), c = UUID()
        try store.store(blobID: a, displayJPEG: bytes(0x2A), expiresAt: nil, version: 0)
        try store.store(blobID: b, displayJPEG: bytes(0x2B), expiresAt: nil, version: 0)
        try store.store(blobID: c, displayJPEG: bytes(0x2C), expiresAt: nil, version: 0)
        try store.setFavourite(a, true)
        try store.setFavourite(b, false)
        // c keeps nil (no explicit choice).
        let favs = store.favourites()
        XCTAssertEqual(favs[a], true)
        XCTAssertEqual(favs[b], false)
        XCTAssertNil(favs[c], "a photo with no explicit choice is absent from the favourites map")
        XCTAssertEqual(favs.count, 2, "only the two explicit choices are present")
    }

    func test_favourite_survivesAcrossStoreInstances() throws {
        let id = UUID()
        do {
            let store = try makeStore()
            try store.store(blobID: id, displayJPEG: bytes(0x24), expiresAt: nil, version: 0)
            try store.setFavourite(id, true)
        }
        let reopened = try makeStore()
        XCTAssertEqual(reopened.favourite(id), true, "the heart is durable on disk")
    }

    func test_setFavourite_doesNotChangeDisplayBytesOrViewTimeOrVersion() throws {
        let store = try makeStore()
        let id = UUID()
        let payload = bytes(0x66, 128)
        try store.store(blobID: id, displayJPEG: payload, expiresAt: nil, version: 9)
        try store.addViewTime(id, delta: 4)
        try store.setFavourite(id, true)
        XCTAssertEqual(try store.read(id), payload, "the heart re-seal leaves the display bytes byte-identical")
        XCTAssertEqual(store.viewTime(id), 4, "the heart re-seal leaves ViewTime intact")
        XCTAssertTrue(store.has(id, version: 9), "the heart re-seal leaves the version fingerprint intact")
    }

    func test_shred_dropsFavouriteWithTheRecord() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x26), expiresAt: nil, version: 0)
        try store.setFavourite(id, true)
        try store.shred(id)
        XCTAssertNil(store.favourite(id), "a shredded photo's heart is gone (crypto-shredded with the record)")
        XCTAssertNil(store.favourites()[id], "the shredded photo is absent from the favourites map")
    }

    func test_oldSidecarWithoutFavourite_decodesAsNil() throws {
        // A sidecar predating the `favourite` field decodes as nil (no explicit choice), not a decode failure.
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
            "viewTime": 5.0
            // NOTE: no "favourite" key.
        ]
        let plaintext = try JSONSerialization.data(withJSONObject: legacy)
        let sealed = try BlobCrypto.seal(plaintext, with: storeKey)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try sealed.write(to: metaURL(id))
        let store = try makeStore()
        XCTAssertNil(store.favourite(id), "a sidecar predating the favourite field decodes as nil (auto)")
        XCTAssertEqual(store.viewTime(id), 5, "the pre-existing viewTime still decodes")
    }

    // MARK: True-aspect crop-relax — the `displayAspect: Double?` field on DisplayCacheRecord (set / persist / shred)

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
        // No sidecar yet — the aspect rides the record's lifecycle, so a set on an uncached blob is a no-op.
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

    func test_setDisplayAspect_doesNotChangeDisplayBytesOrViewTimeOrVersionOrFavourite() throws {
        let store = try makeStore()
        let id = UUID()
        let payload = bytes(0x76, 128)
        try store.store(blobID: id, displayJPEG: payload, expiresAt: nil, version: 9)
        try store.addViewTime(id, delta: 4)
        try store.setFavourite(id, true)
        try store.setDisplayAspect(id, 1.5)
        XCTAssertEqual(try store.read(id), payload, "the aspect re-seal leaves the display bytes byte-identical")
        XCTAssertEqual(store.viewTime(id), 4, "the aspect re-seal leaves ViewTime intact")
        XCTAssertEqual(store.favourite(id), true, "the aspect re-seal leaves the heart intact")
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
    }

    func test_oldSidecarWithoutDisplayAspect_decodesAsNil() throws {
        // A sidecar predating the `displayAspect` field decodes as nil (aspect not yet known), not a failure.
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
        XCTAssertEqual(store.viewTime(id), 5, "the pre-existing viewTime still decodes")
        XCTAssertEqual(store.favourite(id), true, "the pre-existing favourite still decodes")
    }
}
