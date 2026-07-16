import XCTest
@testable import MyClick

/// X21 — Option C scrub bucket strip: fraction → `bucketLabel` mapping + settle-duration + Island / scroll contract.
@MainActor
final class StreamScrubBucketStripTests: XCTestCase {

    private func entry(_ id: BlobID, click: ClickID, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
    }

    /// A 390pt phone minus the grid's gutters — `spineMarks` partitions by the rendered rows, so it needs the same
    /// feed width the Spine hands it (AF59).
    private var spineFeedWidth: CGFloat { 390 - StreamView.contentHPadding * 2 }

    func test_scrubStripTiming_settleIsAboutPointThreeSeconds() {
        XCTAssertEqual(StreamScrubBucketStripTiming.settleDuration, 0.3, accuracy: 1e-9)
        XCTAssertLessThan(StreamScrubBucketStripTiming.appearDuration,
                          StreamScrubBucketStripTiming.settleDuration)
    }

    func test_scrubStripLayout_topInset_clearsIslandWithSafeTop() {
        let screenH: CGFloat = 852
        let safeTop: CGFloat = 59
        let inset = StreamScrubBucketStripLayout.topInset(safeTop: safeTop, screenHeight: screenH)
        XCTAssertEqual(inset, safeTop, accuracy: 0.01,
                       "reported safeTop above floor must win")
        XCTAssertGreaterThan(inset, screenH * StreamScrubBucketStripLayout.islandHeightFloorFraction)
    }

    func test_scrubStripLayout_topInset_floorsUnderReportedSafeTop() {
        let screenH: CGFloat = 852
        let floor = screenH * StreamScrubBucketStripLayout.islandHeightFloorFraction
        let inset = StreamScrubBucketStripLayout.topInset(safeTop: 0, screenHeight: screenH)
        XCTAssertEqual(inset, floor, accuracy: 0.01,
                       "zero safeTop (nested/ignored-safe-area) still clears Island via glass-fraction floor")
        XCTAssertEqual(
            StreamScrubBucketStripLayout.islandHeightFloorFraction,
            ProvenanceLoupeChrome.islandHeightFloorFraction,
            accuracy: 1e-9,
            "same Island floor as provenance / laser-beam")
    }

    func test_scrubStripLayout_leadingInset_clearsSpinePlusGap() {
        // The whole strip (glass included) must start to the RIGHT of the left spine: spine width + a small gap.
        XCTAssertEqual(
            StreamScrubBucketStripLayout.leadingInset,
            StreamingTheme.Metrics.spineWidth + StreamScrubBucketStripLayout.spineClearanceGap,
            accuracy: 1e-9,
            "leading inset = spine column width + clearance gap (reuses the shared spineWidth, no magic number)")
        XCTAssertGreaterThan(StreamScrubBucketStripLayout.leadingInset, StreamingTheme.Metrics.spineWidth,
                             "strip must begin strictly right of the spine so the two never overlap")
        XCTAssertGreaterThan(StreamScrubBucketStripLayout.spineClearanceGap, 0, "there must be a visible gap")
    }

    func test_scrubStripLayout_isActive_duringThumbOrFeedScroll() {
        XCTAssertTrue(StreamScrubBucketStripLayout.isActive(isDraggingThumb: true, feedIsScrolling: false))
        XCTAssertTrue(StreamScrubBucketStripLayout.isActive(isDraggingThumb: false, feedIsScrolling: true),
                      "normal finger-drag scroll must present the strip, not only spine scrub")
        XCTAssertTrue(StreamScrubBucketStripLayout.isActive(isDraggingThumb: true, feedIsScrolling: true))
        XCTAssertFalse(StreamScrubBucketStripLayout.isActive(isDraggingThumb: false, feedIsScrolling: false))
    }

    func test_scrubBucketLabel_feedLevel_mapsFractionToPhotoTime() async throws {
        let click = UUID()
        let cal = Calendar.current
        // The feed-floor scrub label reads the TOP photo's day-period. The two endpoints must land in different
        // PERIODS to differ (the period label drops the clock time), so newest = Afternoon, oldest = Morning.
        let newestAt = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 14))!   // Afternoon
        let oldestAt = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 9))!     // Morning
        let newest = UUID(), oldest = UUID()
        let api = CountingFakeRelay(entries: [
            entry(newest, click: click, at: newestAt),
            entry(oldest, click: click, at: oldestAt),
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.setZoom(.feed)
        XCTAssertTrue(vm.isFeedLevel)
        XCTAssertEqual(vm.spineMarks(feedWidth: spineFeedWidth).count, 2, "feed level ⇒ one mark per photo")
        let top = vm.scrubBucketLabel(forFraction: 0)
        let bottom = vm.scrubBucketLabel(forFraction: 1)
        XCTAssertEqual(top, vm.bucketLabel([vm.visible[0]]),
                       "fraction 0 ⇒ newest feed-row label")
        XCTAssertEqual(bottom, vm.bucketLabel([vm.visible[1]]),
                       "fraction 1 ⇒ oldest feed-row label")
        XCTAssertNotEqual(top, bottom, "endpoints must resolve to different photos (different periods)")
    }

    func test_scrubBucketLabel_zoomedOut_mapsFractionToClusterLabel() async throws {
        let click = UUID()
        let cal = Calendar.current
        // A Morning burst and an Afternoon burst on the same day ⇒ two day-period buckets.
        let base = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 8))!    // Morning
        var entries: [StreamEntry] = []
        for i in 0..<5 {
            entries.append(entry(UUID(), click: click, at: base.addingTimeInterval(Double(i) * 6)))
        }
        let later = base.addingTimeInterval(8 * 3600)   // 16:00 — Afternoon
        for i in 0..<5 {
            entries.append(entry(UUID(), click: click, at: later.addingTimeInterval(Double(i) * 6)))
        }
        let api = CountingFakeRelay(entries: entries)
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.setRung(3)
        XCTAssertFalse(vm.isFeedLevel)
        let groups = vm.clusters()
        XCTAssertEqual(groups.count, 2, "Morning + Afternoon ⇒ two buckets")
        // AF59 — the SCRUB LABEL still reads `clusters()` (a label names a time bucket); only the spine's MARKS
        // moved onto the rendered rows. So the mark count no longer tracks the bucket count, and must not be
        // asserted to: what this test pins is the label's fraction → cluster mapping, below.
        XCTAssertFalse(vm.spineMarks(feedWidth: spineFeedWidth).isEmpty, "the spine still projects marks when zoomed")
        let top = vm.scrubBucketLabel(forFraction: 0)
        let bottom = vm.scrubBucketLabel(forFraction: 1)
        XCTAssertEqual(top, vm.bucketLabel(groups[0].entries),
                       "fraction 0 ⇒ newest cluster's bucketLabel")
        XCTAssertEqual(bottom, vm.bucketLabel(groups[1].entries),
                       "fraction 1 ⇒ oldest cluster's bucketLabel")
        XCTAssertNotEqual(top, bottom)
        XCTAssertTrue(top.contains("photos") || bottom.contains("photos"),
                      "multi-photo clusters carry a count suffix")
    }

    /// Stream Task 4 — the scrub label must resolve the bucket from the TOP-OF-VIEWPORT ITEM position in the
    /// continuous single-section layout, not from `fraction × bucketCount` (the old section/mark derivation).
    /// The `[3,2,8]` layout is chosen so the two disagree: at fraction 0.5 the true top item is #6 (bucket 2),
    /// while `round((bucketCount-1) × 0.5)` would land on bucket 1.
    func test_scrubBucketLabel_zoomedOut_resolvesBucketFromTopItemNotFraction() async throws {
        let click = UUID()
        let cal = Calendar.current
        let base = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 8))!
        var entries: [StreamEntry] = []
        // Three day-period bursts on one day — Morning, Afternoon, Evening (6s intra ⇒ each stays one bucket).
        // `visible` is newest-first, so the NEWEST (Evening) burst is bucket 0. Sizes give feed-order cluster
        // counts [3, 2, 8] — 13 items total.
        for i in 0..<8 { entries.append(entry(UUID(), click: click, at: base.addingTimeInterval(Double(i) * 6))) }          // Morning (oldest) ⇒ bucket 2 (8)
        let middle = base.addingTimeInterval(6 * 3600)   // 14:00 — Afternoon
        for i in 0..<2 { entries.append(entry(UUID(), click: click, at: middle.addingTimeInterval(Double(i) * 6))) }        // Afternoon (middle) ⇒ bucket 1 (2)
        let newest = base.addingTimeInterval(10 * 3600)  // 18:00 — Evening
        for i in 0..<3 { entries.append(entry(UUID(), click: click, at: newest.addingTimeInterval(Double(i) * 6))) }        // Evening (newest) ⇒ bucket 0 (3)

        let vm = StreamViewModel(api: CountingFakeRelay(entries: entries), readState: ReadStateStore())
        await vm.load()
        vm.setRung(3)
        XCTAssertFalse(vm.isFeedLevel)
        let groups = vm.clusters()
        XCTAssertEqual(groups.map { $0.entries.count }, [3, 2, 8],
                       "newest-first cluster counts define the continuous item layout")

        // Fraction 0.5 ⇒ top item round(12 × 0.5) = 6, which lands in bucket 2 (items 5…12). The OLD mapping
        // (round((3-1) × 0.5) = 1) would have named bucket 1 — this is the exact behaviour the fix changes.
        let mid = vm.scrubBucketLabel(forFraction: 0.5)
        XCTAssertEqual(mid, vm.bucketLabel(groups[2].entries),
                       "top item 6 in [3,2,8] resolves bucket 2 (item-based derivation)")
        XCTAssertNotEqual(mid, vm.bucketLabel(groups[1].entries),
                          "must NOT be the fraction×bucketCount bucket (old header/mark derivation)")

        // Edge: fraction 0 ⇒ top item 0 ⇒ bucket 0; fraction 1 ⇒ oldest item ⇒ last bucket.
        XCTAssertEqual(vm.scrubBucketLabel(forFraction: 0), vm.bucketLabel(groups[0].entries),
                       "top item 0 resolves bucket 0")
        XCTAssertEqual(vm.scrubBucketLabel(forFraction: 1), vm.bucketLabel(groups[2].entries),
                       "bottom item resolves the last (oldest) bucket")
    }

    // MARK: Stream Task 5 — spine bucket-boundary tick fractions (same clusters() source as the scrub label)

    func test_bucketBoundaryFractions_feedLevel_isEmpty() async throws {
        let click = UUID()
        let base = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 10))!
        let api = CountingFakeRelay(entries: [
            entry(UUID(), click: click, at: base),
            entry(UUID(), click: click, at: base.addingTimeInterval(-600)),
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.setZoom(.feed)
        XCTAssertTrue(vm.isFeedLevel)
        XCTAssertTrue(vm.bucketBoundaryFractions.isEmpty,
                      "Feed level has no gap-cluster bucketing ⇒ the spine draws no boundary ticks")
    }

    func test_bucketBoundaryFractions_zoomedOut_matchesHelperOverClusterCounts() async throws {
        // The same [3,2,8] fixture the scrub-label item-derivation test uses (Morning + Afternoon + Evening ⇒
        // three day-period buckets).
        let click = UUID()
        let base = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 8))!
        var entries: [StreamEntry] = []
        for i in 0..<8 { entries.append(entry(UUID(), click: click, at: base.addingTimeInterval(Double(i) * 6))) }
        let middle = base.addingTimeInterval(6 * 3600)   // 14:00 — Afternoon
        for i in 0..<2 { entries.append(entry(UUID(), click: click, at: middle.addingTimeInterval(Double(i) * 6))) }
        let newest = base.addingTimeInterval(10 * 3600)  // 18:00 — Evening
        for i in 0..<3 { entries.append(entry(UUID(), click: click, at: newest.addingTimeInterval(Double(i) * 6))) }

        let vm = StreamViewModel(api: CountingFakeRelay(entries: entries), readState: ReadStateStore())
        await vm.load()
        vm.setRung(3)
        XCTAssertFalse(vm.isFeedLevel)
        let counts = vm.clusters().map { $0.entries.count }
        XCTAssertEqual(counts, [3, 2, 8], "newest-first cluster counts")
        let got = vm.bucketBoundaryFractions
        let want = StreamBucketBoundaries.bucketFractions(clusterCounts: counts)
        XCTAssertEqual(got.count, want.count)
        for (g, w) in zip(got, want) { XCTAssertEqual(g, w, accuracy: 1e-9) }
        // Interior boundaries only (bucket 0's start at 0 omitted); strictly inside (0, 1).
        XCTAssertEqual(got.count, 2, "two interior seams between three clusters")
        for f in got { XCTAssertGreaterThan(f, 0); XCTAssertLessThan(f, 1) }
    }

    func test_scrubBucketLabel_emptyFeed_isEmptyString() async throws {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        await vm.load()
        XCTAssertEqual(vm.scrubBucketLabel(forFraction: 0.5), "")
    }

    // MARK: AF12 — the scrub cue reflects ACTIVE FILTERS (compact monochrome glyphs)

    /// Reset every persisted display filter back to its default, so these tests neither read nor leak
    /// cross-test UserDefaults pollution (this class has no shared setUp).
    private func resetPersistedFilters() {
        AppSettings.storeStreamHeartFilter(false)
        AppSettings.storeStreamUnseenFilter(false)
        AppSettings.storeStreamShowHiddenPhotos(false)
        AppSettings.storeStreamSide(.both)
        AppSettings.storeStreamHiddenClicks([])
    }

    func test_scrubActiveFilterGlyphs_noFilters_isEmpty() async throws {
        defer { resetPersistedFilters() }
        let click = UUID()
        let vm = StreamViewModel(api: CountingFakeRelay(entries: [entry(UUID(), click: click, at: Date())]),
                                 readState: ReadStateStore())
        await vm.load()
        vm.heartFilterOn = false; vm.unseenFilterOn = false; vm.showHiddenPhotos = false; vm.side = .both
        XCTAssertTrue(vm.scrubActiveFilterGlyphs.isEmpty,
                      "no active filter ⇒ the cue shows nothing extra beyond the bucket")
    }

    func test_scrubActiveFilterGlyphs_reflectActiveFilters_symbolsMirrorToolbar() async throws {
        defer { resetPersistedFilters() }
        let click = UUID()
        let vm = StreamViewModel(api: CountingFakeRelay(entries: [entry(UUID(), click: click, at: Date())]),
                                 readState: ReadStateStore())
        await vm.load()
        vm.side = .both
        vm.heartFilterOn = true
        vm.unseenFilterOn = true
        vm.showHiddenPhotos = true
        XCTAssertEqual(vm.scrubActiveFilterGlyphs.map { $0.symbol }, ["heart.fill", "circle.dotted", "eye"],
                       "each active filter contributes its toolbar-matching monochrome glyph, in order")

        // Direction contributes ONLY when not the default .both, and uses the shared StreamSide glyph.
        vm.side = .inbound
        XCTAssertEqual(vm.scrubActiveFilterGlyphs.map { $0.symbol },
                       ["heart.fill", "circle.dotted", "eye", StreamSide.inbound.directionGlyph],
                       "a non-default direction adds its arrow glyph")
        vm.side = .both
        XCTAssertFalse(vm.scrubActiveFilterGlyphs.contains { $0.symbol == StreamSide.both.directionGlyph },
                       "the default Both direction adds no glyph")
    }

    func test_scrubActiveFilterGlyphs_hiddenClickAddsFilterGlyph() async throws {
        defer { resetPersistedFilters() }
        let click = UUID()
        let vm = StreamViewModel(api: CountingFakeRelay(entries: [entry(UUID(), click: click, at: Date())]),
                                 readState: ReadStateStore())
        await vm.load()
        vm.heartFilterOn = false; vm.unseenFilterOn = false; vm.showHiddenPhotos = false; vm.side = .both
        XCTAssertTrue(vm.scrubActiveFilterGlyphs.isEmpty, "precondition: no filters")

        vm.toggleHidden(click)   // hide the only subscribed Click ⇒ excludedClickCount > 0
        XCTAssertGreaterThan(vm.excludedClickCount, 0)
        XCTAssertEqual(vm.scrubActiveFilterGlyphs.map { $0.symbol }, ["line.3.horizontal.decrease.circle"],
                       "a hidden Click surfaces the Clicks-filtered glyph")
    }
}
