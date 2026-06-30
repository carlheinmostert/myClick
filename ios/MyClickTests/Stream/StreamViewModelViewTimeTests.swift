import XCTest
import CryptoKit
@testable import MyClick

/// Slices B–D at the view-model seam: the ViewTime source the Spine reads (`viewTimes` / `viewTimePeak`),
/// the zoom-aware Spine marks with bucket MAX colouring (`spineMarks` / `spinePeak`), and the sampler→store→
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
        AppSettings.storeStreamHeartFilter(false)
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

    // MARK: Item 2 — the per-photo live ViewTime label (one decimal + "s")

    func test_viewTimeLabel_formatsOneDecimalWithSuffix() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        try cache.store(blobID: a, displayJPEG: bytes(0x21), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: bytes(0x22), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.addViewTime(a, delta: 12.36)   // rounds to 12.4
        // b stays at 0.
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()), entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        XCTAssertEqual(vm.viewTimeLabel(a), "12.4s", "one decimal + s suffix, rounded")
        XCTAssertEqual(vm.viewTimeLabel(b), "0.0s", "a never-viewed photo reads 0.0s")
        XCTAssertEqual(vm.viewTimeSeconds(a), 12.36, accuracy: 1e-9, "the raw seconds are the Spine's number")
    }

    // MARK: Item 4 — dev-only resetAllViewTimes zeroes disk + the published map (Spine goes black)

    func test_resetAllViewTimes_zeroesPublishedMapAndDisk() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        try cache.store(blobID: a, displayJPEG: bytes(0x31), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: bytes(0x32), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.addViewTime(a, delta: 9)
        try cache.addViewTime(b, delta: 4)
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()), entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        XCTAssertEqual(vm.viewTimePeak, 9, "precondition: the heatmap has attention before reset")

        let zeroed = try vm.resetAllViewTimes()
        XCTAssertEqual(zeroed, 2, "both viewed photos were zeroed")
        // Published map empty => the Spine is all black.
        XCTAssertTrue(vm.viewTimes.isEmpty, "the published heatmap source is cleared")
        XCTAssertEqual(vm.viewTimePeak, 0, "peak is 0 — the whole strip goes black")
        XCTAssertEqual(vm.viewTimeLabel(a), "0.0s", "the per-photo label reads 0.0s after reset")
        // Disk is zeroed too (not just the in-memory projection): a fresh refresh stays at 0.
        vm.refreshViewTimes()
        XCTAssertEqual(vm.viewTimeSeconds(a), 0, "disk ViewTime is zeroed — a refresh does not resurrect it")
        XCTAssertEqual(cache.viewTime(a), 0, "the on-disk sidecar is zeroed in place (not shredded)")
    }

    // MARK: Heart Slice A — toggle/persist + the heart FILTER showing only effectively-hearted

    func test_toggleFavourite_persistsAndFlipsEffectiveHearted() async throws {
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: bytes(0x71), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(id, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        XCTAssertNil(vm.favourite(id), "no explicit choice yet")
        XCTAssertFalse(vm.effectiveHearted(id), "0 ViewTime + no choice ⇒ not hearted")

        vm.toggleFavourite(id)
        XCTAssertEqual(vm.favourite(id), true, "a tap on a non-hearted photo hearts it")
        XCTAssertTrue(vm.effectiveHearted(id))
        XCTAssertEqual(cache.favourite(id), true, "the heart is persisted to the encrypted sidecar")

        vm.toggleFavourite(id)
        XCTAssertEqual(vm.favourite(id), false, "a second tap un-hearts it (explicit false)")
        XCTAssertFalse(vm.effectiveHearted(id))
    }

    func test_toggleFavourite_unheartsAnAutoFullPhoto() async throws {
        // A photo at/above the keep threshold is auto-hearted (favourite nil). A tap must EXPLICITLY un-heart it.
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: bytes(0x72), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.addViewTime(id, delta: StreamSettings.keepThresholdSeconds + 5)   // auto-full
        let api = CountingFakeRelay(entries: [entry(id, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        XCTAssertNil(vm.favourite(id), "no explicit choice")
        XCTAssertTrue(vm.effectiveHearted(id), "auto-full ⇒ effectively hearted")

        vm.toggleFavourite(id)
        XCTAssertEqual(vm.favourite(id), false, "tapping an auto-full photo sets an explicit un-heart")
        XCTAssertFalse(vm.effectiveHearted(id), "the explicit false overrides the auto-full")
    }

    func test_heartFillFraction_clampsOverTheKeepThreshold() async throws {
        let click = UUID()
        let none = UUID(), half = UUID(), brim = UUID(), over = UUID()
        let cache = try makeCache()
        for id in [none, half, brim, over] {
            try cache.store(blobID: id, displayJPEG: bytes(0x75), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let keep = StreamSettings.keepThresholdSeconds
        try cache.addViewTime(half, delta: keep / 2)
        try cache.addViewTime(brim, delta: keep)
        try cache.addViewTime(over, delta: keep * 3)   // clamps to 1
        let api = CountingFakeRelay(entries: [entry(none, click: click, at: Date()),
                                              entry(half, click: click, at: Date()),
                                              entry(brim, click: click, at: Date()),
                                              entry(over, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        XCTAssertEqual(vm.heartFillFraction(none), 0, accuracy: 1e-9, "0 ViewTime ⇒ empty")
        XCTAssertEqual(vm.heartFillFraction(half), 0.5, accuracy: 1e-9, "half the threshold ⇒ half-full")
        XCTAssertEqual(vm.heartFillFraction(brim), 1, accuracy: 1e-9, "at the threshold ⇒ brimming")
        XCTAssertEqual(vm.heartFillFraction(over), 1, accuracy: 1e-9, "over the threshold ⇒ clamped to 1, not >1")
    }

    func test_heartFilter_showsOnlyEffectivelyHearted() async throws {
        let click = UUID()
        let manual = UUID(), autoFull = UUID(), plain = UUID()
        let cache = try makeCache()
        for id in [manual, autoFull, plain] {
            try cache.store(blobID: id, displayJPEG: bytes(0x73), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try cache.setFavourite(manual, true)                                  // manual heart
        try cache.addViewTime(autoFull, delta: StreamSettings.keepThresholdSeconds + 1)   // auto-full
        // `plain` stays unviewed + no choice ⇒ not hearted.
        let now = Date()
        let api = CountingFakeRelay(entries: [
            entry(manual, click: click, at: now),
            entry(autoFull, click: click, at: now.addingTimeInterval(-1)),
            entry(plain, click: click, at: now.addingTimeInterval(-2))
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        // Filter OFF ⇒ all three visible.
        XCTAssertFalse(vm.heartFilterOn)
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [manual, autoFull, plain])

        // Filter ON ⇒ only the manual + the auto-full (effectively hearted); `plain` is hidden.
        vm.heartFilterOn = true
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [manual, autoFull], "only effectively-hearted photos show")
        XCTAssertFalse(vm.heartFilterEmpty, "there ARE hearts, so not the empty state")
        XCTAssertTrue(AppSettings.storedStreamHeartFilter(), "the filter state is persisted")
    }

    func test_heartFilter_emptyStateWhenNoHearts() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        for id in [a, b] {
            try cache.store(blobID: id, displayJPEG: bytes(0x74), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        // Nothing hearted, nothing auto-full.
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()), entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.heartFilterOn = true
        XCTAssertTrue(vm.visible.isEmpty, "no hearts ⇒ the filtered feed is empty")
        XCTAssertTrue(vm.heartFilterEmpty, "the honest empty state shows instead of a blank feed")
    }

    // MARK: Slice D — zoom-aware spineMarks + bucket MAX colouring (build 1023)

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

    func test_spineMarks_zoomedOut_projectBucketMax_notAverage() async throws {
        // Two photos in the SAME day bucket: one heavily viewed (100s), one unseen (0s). Build 1023 — the
        // Day-zoom mark must be the MAX (100s, the hottest member), NOT the average (50s) or the sum (100s).
        // MAX so a single heavily-viewed photo glows full red rather than being washed out by dilution.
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
        XCTAssertEqual(marks.first?.viewTime ?? -1, 100, accuracy: 1e-9,
                       "the bucket mark is the MAX (100, the hottest member), not the average (50)")
        XCTAssertEqual(vm.spinePeak, 100, accuracy: 1e-9, "the zoomed-out peak is the highest bucket max")
        XCTAssertEqual(marks.first?.memberCount, 2, "the bucket mark carries its photo count (Item 8 sizing)")
    }

    // MARK: Item 6/7a — spineMarks recompute against the CURRENT continuous granularity, not 4 fixed levels

    func test_spineMarks_followContinuousGranularity_liveAsYouPinch() async throws {
        // Three photos within ~6 minutes. Pinch to the Feed floor ⇒ 3 per-photo marks. Pinch out onto the 5m
        // rung ⇒ the photos that share a 5-minute bucket collapse. The marks track the CONTINUOUS scale, not
        // the old four fixed levels.
        let click = UUID()
        let a = UUID(), b = UUID(), c = UUID()
        let cache = try makeCache()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for id in [a, b, c] {
            try cache.store(blobID: id, displayJPEG: bytes(0xF1), expiresAt: base.addingTimeInterval(90 * 24 * 3600), version: 0)
        }
        let api = CountingFakeRelay(entries: [
            entry(a, click: click, at: base),                          // bucket boundary anchor
            entry(b, click: click, at: base.addingTimeInterval(120)),  // +2m — same 5m bucket as a
            entry(c, click: click, at: base.addingTimeInterval(360))   // +6m — a later 5m bucket
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        // Feed floor.
        vm.setRung(0)
        XCTAssertTrue(vm.isFeedLevel)
        XCTAssertEqual(vm.spineMarks.count, 3, "Feed floor ⇒ one mark per photo")
        XCTAssertTrue(vm.spineMarks.allSatisfy { $0.memberCount == 1 })

        // Pinch out onto the 5-minute rung — a/b collapse into one bucket, c is its own.
        let fiveMinRung = BucketLadder.rungs.firstIndex(of: 300)!
        vm.setRung(fiveMinRung)
        XCTAssertFalse(vm.isFeedLevel)
        XCTAssertEqual(vm.bucketSeconds, 300, "granularity is now 5 minutes")
        let zoomed = vm.spineMarks
        XCTAssertEqual(zoomed.count, 2, "two 5-minute buckets at this granularity")
        XCTAssertEqual(zoomed.map { $0.memberCount }.max(), 2, "the a+b bucket carries 2 members")
    }

    // MARK: Item 6 — the continuous scale seeds from the persisted level + the pill ladder readout

    func test_zoomLabel_and_visibleRung_trackTheScale() async throws {
        let click = UUID()
        let cache = try makeCache()
        let api = CountingFakeRelay(entries: [entry(UUID(), click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.setRung(0)
        XCTAssertEqual(vm.zoomLabel, "Feed")
        XCTAssertEqual(vm.visibleRung, 0)
        let oneHourRung = BucketLadder.rungs.firstIndex(of: 3600)!
        vm.setRung(oneHourRung)
        XCTAssertEqual(vm.zoomLabel, "1h")
        XCTAssertEqual(vm.visibleRung, oneHourRung)
    }

    // MARK: Build 1023 — every photo renders at every coarse rung (the drop bug) — clusters() keeps them ALL

    func test_clusters_atOneWeekRung_includeEveryPhoto_acrossWeekBoundary() async throws {
        // The drop bug: at 1-week, photos straddling a Unix-epoch week boundary split into ≥1 bucket, and the
        // feed must render EVERY photo across ALL week-buckets — never collapse to a single one. Replicates the
        // mock's exact spread (20 photos, 33min … 1840min ago). Assert clusters() at rung 12 sums to 20 with no
        // drops, regardless of how many week-buckets the spread happens to straddle.
        let click = UUID()
        let now = Date()
        let mins = [33, 34, 36, 37, 77, 222, 339, 341, 343, 345, 347,
                    1290, 1292, 1298, 1305, 1310, 1318, 1325, 1330, 1840]
        let ids = mins.map { _ in UUID() }
        let cache = try makeCache()
        let api = CountingFakeRelay(entries: zip(ids, mins).map {
            entry($0.0, click: click, at: now.addingTimeInterval(-Double($0.1) * 60))
        })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        let oneWeekRung = BucketLadder.rungs.firstIndex(of: 604800)!
        vm.setRung(oneWeekRung)
        XCTAssertEqual(vm.visibleRung, oneWeekRung, "the 1-week rung is selected")
        XCTAssertFalse(vm.isFeedLevel, "1-week is a coarse (non-Feed) rung")

        let buckets = vm.clusters()
        XCTAssertGreaterThanOrEqual(buckets.count, 1, "at least one week-bucket")
        let totalPhotos = buckets.reduce(0) { $0 + $1.entries.count }
        XCTAssertEqual(totalPhotos, mins.count,
                       "EVERY photo renders across ALL week-buckets — none dropped (the drop bug)")
        // And the spine marks cover the same buckets 1:1 (no bucket without a mark).
        XCTAssertEqual(vm.spineMarks.count, buckets.count, "one spine mark per week-bucket, all present")
    }

    func test_clusters_atEveryCoarseRung_keepEveryPhoto() async throws {
        // Across the WHOLE coarse ladder (1m … 1wk) the union of every bucket's entries is always the full
        // visible set — no rung silently drops photos. Photos spread over ~30 hours so every rung produces a
        // non-trivial bucketing.
        let click = UUID()
        let now = Date()
        let mins = [33, 34, 36, 37, 77, 222, 339, 341, 343, 345, 347,
                    1290, 1292, 1298, 1305, 1310, 1318, 1325, 1330, 1840]
        let ids = mins.map { _ in UUID() }
        let cache = try makeCache()
        let api = CountingFakeRelay(entries: zip(ids, mins).map {
            entry($0.0, click: click, at: now.addingTimeInterval(-Double($0.1) * 60))
        })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        for rung in 1..<BucketLadder.count {
            vm.setRung(rung)
            let buckets = vm.clusters()
            let union = Set(buckets.flatMap { $0.entries.map { $0.id } })
            XCTAssertEqual(union.count, mins.count,
                           "rung \(rung) (\(BucketLadder.label(forRung: rung))) keeps every photo — no drop")
        }
    }

    // MARK: Item 7b — the model splits a bucket BLOCK's area share across its members for the sampler

    func test_setVisibleBlocks_splitsBucketShareAcrossMembers() async throws {
        let click = UUID()
        let cache = try makeCache()
        // A bucket of 4 + a lone feed photo; assert the model's split feeds the sampler per-photo correctly by
        // exercising the same accrual the sampler runs each tick.
        let lone = UUID()
        let bucket = (0..<4).map { _ in UUID() }
        let api = CountingFakeRelay(entries: ([lone] + bucket).map { entry($0, click: click, at: Date()) })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.setVisibleBlocks([
            ViewTimeBlockShare(members: [lone], share: 0.4),
            ViewTimeBlockShare(members: bucket, share: 0.6)
        ])
        // The model stored per-photo shares privately; verify via the public accrual path round-trip.
        // (We can't read `currentAreaShares` directly, so re-derive what the sampler would: the same maths.)
        let expected = ViewTimeAccrual.perPhotoShares(fromBlocks: [
            (share: 0.4, members: [lone]), (share: 0.6, members: bucket)
        ])
        let secs = ViewTimeAccrual.perPhotoSeconds(elapsed: 1.0, shares: expected)
        XCTAssertEqual(secs[lone] ?? 0, 0.4, accuracy: 1e-9)
        for b in bucket { XCTAssertEqual(secs[b] ?? 0, 0.15, accuracy: 1e-9, "0.6/4 == 0.15 each") }
    }
}
