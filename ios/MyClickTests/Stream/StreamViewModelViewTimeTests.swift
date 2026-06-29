import XCTest
import CryptoKit
@testable import MyClick

/// Slices B–D at the view-model seam: the ViewTime source the Spine reads (`viewTimes` / `viewTimePeak`),
/// the zoom-aware Spine marks with bucket averaging (`spineMarks` / `spinePeak`), and the sampler→store→
/// refresh round-trip. Reuses the same encrypted on-disk cache + counting fake relay as the cache tests.
@MainActor
final class StreamViewModelViewTimeTests: XCTestCase {
    private var dir: URL!
    private let cacheKey = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("vm-vt-\(UUID().uuidString)")
        AppSettings.storeStreamSide(.inbound)
        AppSettings.storeStreamHiddenClicks([])
        AppSettings.storeStreamZoom(.feed)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeCache() throws -> StreamDisplayCacheStore {
        try StreamDisplayCacheStore(directory: dir, keyProvider: cacheKey)
    }
    private func bytes(_ seed: UInt8) -> Data { Data(repeating: seed, count: 64) }
    private func entry(_ id: BlobID, click: ClickID, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
    }

    // MARK: viewTimes / viewTimePeak from the on-device cache (the heatmap source)

    func test_refreshViewTimes_readsPersistedSeconds_andPeak() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        try cache.store(blobID: a, displayJPEG: bytes(0xA1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: bytes(0xB1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.addViewTime(a, delta: 9)
        try cache.addViewTime(b, delta: 3)

        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()),
                                              entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()   // reload() calls refreshViewTimes()

        XCTAssertEqual(vm.viewTimes[a], 9)
        XCTAssertEqual(vm.viewTimes[b], 3)
        XCTAssertEqual(vm.viewTimePeak, 9, "the peak is the single most-viewed photo's seconds")
    }

    func test_retract_dropsViewTimeFromTheMap() async throws {
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: bytes(0xC1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.addViewTime(id, delta: 6)
        // An OUTBOUND blob so retract is permitted.
        let outbound = StreamEntry(id: id, clickID: click, side: .outbound, uploadedAt: Date(),
                                   expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
        AppSettings.storeStreamSide(.outbound)
        let api = CountingFakeRelay(entries: [outbound])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        XCTAssertEqual(vm.viewTimes[id], 6)
        vm.retract(id)
        // Let the retract Task run.
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(vm.viewTimes[id], "a retracted photo's ViewTime is dropped from the heatmap source")
    }

    // MARK: Slice D — zoom-aware spineMarks + bucket averaging (§2.4)

    func test_spineMarks_atFeedLevel_arePerPhoto() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        for id in [a, b] {
            try cache.store(blobID: id, displayJPEG: bytes(0xD1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try cache.addViewTime(a, delta: 10)
        try cache.addViewTime(b, delta: 2)
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: now),
                                              entry(b, click: click, at: now.addingTimeInterval(-5))])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.setZoom(.feed)

        let marks = vm.spineMarks
        XCTAssertEqual(marks.count, 2, "one mark per photo at the feed level")
        XCTAssertEqual(marks.first(where: { $0.id == a })?.viewTime, 10)
        XCTAssertEqual(marks.first(where: { $0.id == b })?.viewTime, 2)
        XCTAssertEqual(vm.spinePeak, 10)
    }

    func test_spineMarks_zoomedOut_projectBucketAverage_notSum() async throws {
        // Two photos in the SAME day bucket: one heavily viewed (100s), one unseen (0s). The Day-zoom mark
        // must be the AVERAGE (50s), not the sum (100s) or max (100s) — §2.4, so the relative scale stays
        // honest as you zoom.
        let click = UUID()
        let hot = UUID(), cold = UUID()
        let cache = try makeCache()
        for id in [hot, cold] {
            try cache.store(blobID: id, displayJPEG: bytes(0xE1), expiresAt: Date().addingTimeInterval(90 * 24 * 3600), version: 0)
        }
        try cache.addViewTime(hot, delta: 100)
        // cold stays at 0
        // Both within the same day so they share one Day bucket.
        let base = Date(timeIntervalSince1970: 1_700_000_000)   // a fixed instant
        let api = CountingFakeRelay(entries: [
            StreamEntry(id: hot, clickID: click, side: .inbound, uploadedAt: base,
                        expiresAt: base.addingTimeInterval(90 * 24 * 3600), faceCount: 1, renderSeed: 1, version: 0),
            StreamEntry(id: cold, clickID: click, side: .inbound, uploadedAt: base.addingTimeInterval(60),
                        expiresAt: base.addingTimeInterval(90 * 24 * 3600), faceCount: 1, renderSeed: 1, version: 0)
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.setZoom(.day)

        let marks = vm.spineMarks
        XCTAssertEqual(marks.count, 1, "the two same-day photos collapse onto one Day-bucket mark")
        XCTAssertEqual(marks.first?.viewTime ?? -1, 50, accuracy: 1e-9,
                       "the bucket mark is the AVERAGE (50), not the sum (100) or max (100)")
        XCTAssertEqual(vm.spinePeak, 50, accuracy: 1e-9, "the zoomed-out peak is the highest bucket average")
    }
}
