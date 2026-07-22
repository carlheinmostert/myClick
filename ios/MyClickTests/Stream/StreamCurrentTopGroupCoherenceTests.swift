import XCTest
@testable import MyClick

/// The current-group spotlight's COHERENCE contract (AN-T5 / OCD48):
/// 1. Active bucket = most visible pixel area (with hysteresis) — not merely the top-of-viewport item.
/// 2. Scrub caption and spotlight stay locked to the same `currentTopGroupKey`.
/// 3. The spine bridge still publishes the INDEX axis for thumb geometry (orthogonal to spotlight selection).
@MainActor
final class StreamCurrentTopGroupCoherenceTests: XCTestCase {

    private func entry(_ id: BlobID, click: ClickID, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
    }

    /// Thirteen photos on one day in three day-period buckets whose FEED-ORDER (newest-first) counts are
    /// [3, 2, 8]: an Evening burst of 3, an Afternoon pair, then a Morning run of 8.
    private func loadedModel() async -> StreamViewModel {
        let click = UUID()
        let cal = Calendar.current
        func at(_ hour: Int, _ minute: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: hour, minute: minute))!
        }
        var entries: [StreamEntry] = []
        for i in 0..<3 { entries.append(entry(UUID(), click: click, at: at(19, i))) }   // Evening   (newest)
        for i in 0..<2 { entries.append(entry(UUID(), click: click, at: at(14, i))) }   // Afternoon
        for i in 0..<8 { entries.append(entry(UUID(), click: click, at: at(8, i))) }    // Morning   (oldest)
        let vm = StreamViewModel(api: CountingFakeRelay(entries: entries), readState: ReadStateStore())
        await vm.load()
        vm.setRung(3)                                                                   // zoomed out ⇒ clusters() populated
        return vm
    }

    // MARK: - Fixture geometry (bridge axis regression)
    //
    // A masonry feed scrolled 1000pt down a 9200pt scrollable span, with the top-most VISIBLE item being #5:
    //   INDEX  axis: 5 / 13            = 0.3846 → item 5  → bucket 2 (Morning)
    //   POINTS axis: 1000 / 9200       = 0.1087 → item 1  → bucket 0 (Evening)    ← the old defect
    private static let offsetMinY: CGFloat = -1000
    private static let viewport: CGFloat = 800
    private static let content: CGFloat = 10_000
    private static let firstVisibleIndex = 5
    private static let visibleCount = 3
    private static let total = 13
    private static let feedWidth: CGFloat = 390

    private func publishScroll(_ vm: StreamViewModel,
                               shares: [ViewTimeAreaShare] = []) {
        vm.gridFlushScrollPublish(offsetMinY: Self.offsetMinY,
                                  viewport: Self.viewport,
                                  content: Self.content,
                                  firstVisibleIndex: Self.firstVisibleIndex,
                                  visibleCount: Self.visibleCount,
                                  total: Self.total,
                                  visibleShares: shares,
                                  feedWidth: Self.feedWidth)
    }

    private func share(_ id: BlobID, _ area: Double) -> ViewTimeAreaShare {
        ViewTimeAreaShare(blobID: id, share: area)
    }

    // MARK: - Area dominance (AN-T5)

    /// Straddle: top-of-viewport item still belongs to Evening, but Morning already owns most of the pixels.
    /// Top-item rule would keep Evening lit; area dominance must switch to Morning.
    func test_currentTopGroup_straddle_switchesToAreaDominantBucket() async throws {
        let vm = await loadedModel()
        XCTAssertEqual(vm.visible.count, Self.total)

        // Seed sticky current on Evening (bucket 0) via the share-less fallback (top item 0).
        vm.refreshCurrentTopGroup(forFraction: 0)
        let eveningKey = try XCTUnwrap(vm.currentTopGroupKey)
        XCTAssertEqual(eveningKey, vm.spotlightBucketKey(of: vm.visible[0].id))

        // Viewport: one Evening cell peeking (0.12) + Morning dominating (0.70). Top index still 0.
        let shares = [
            share(vm.visible[0].id, 0.12),
            share(vm.visible[5].id, 0.35),
            share(vm.visible[6].id, 0.35),
        ]
        publishScroll(vm, shares: shares)

        let morningKey = try XCTUnwrap(vm.spotlightBucketKey(of: vm.visible[5].id))
        XCTAssertEqual(vm.currentTopGroupKey, morningKey,
                       "area-dominant Morning must win over a peeking Evening top cell")
        XCTAssertNotEqual(vm.currentTopGroupKey, eveningKey)
    }

    /// Near-tie hysteresis: challenger slightly ahead must NOT flip the sticky current.
    func test_currentTopGroup_hysteresis_preventsFlipFlop() async throws {
        let vm = await loadedModel()
        vm.refreshCurrentTopGroup(forFraction: 0)
        let eveningKey = try XCTUnwrap(vm.currentTopGroupKey)

        // Evening 0.40 vs Afternoon 0.43 — lead is sub-threshold for both 10% and one-row bars.
        let shares = [
            share(vm.visible[0].id, 0.20),
            share(vm.visible[1].id, 0.20),
            share(vm.visible[3].id, 0.22),
            share(vm.visible[4].id, 0.21),
        ]
        publishScroll(vm, shares: shares)
        XCTAssertEqual(vm.currentTopGroupKey, eveningKey,
                       "sub-threshold lead must keep the sticky bucket")
    }

    /// Caption and highlight stay locked to the same bucket after an area-dominance switch.
    func test_scrubLabel_staysLockedToSpotlitBucket() async throws {
        let vm = await loadedModel()
        vm.refreshCurrentTopGroup(forFraction: 0)

        let shares = [
            share(vm.visible[0].id, 0.12),
            share(vm.visible[5].id, 0.35),
            share(vm.visible[6].id, 0.35),
        ]
        publishScroll(vm, shares: shares)

        let groups = vm.clusters()
        let spotlitBucket = try XCTUnwrap(groups.firstIndex { $0.key == vm.currentTopGroupKey },
                                          "the reported top group must be one of the live buckets")
        XCTAssertEqual(vm.scrubBucketLabel(forFraction: vm.spineScroll.fraction),
                       vm.bucketLabel(groups[spotlitBucket].entries),
                       "the scrub label must name the same bucket the spotlight lights")
        XCTAssertEqual(Set(groups.map { vm.bucketLabel($0.entries) }).count, groups.count,
                       "Morning / Afternoon / Evening labels must be distinct for this to discriminate")
    }

    // MARK: - Bridge axis (regression — thumb geometry, not spotlight selection)

    func test_fixtureGeometry_makesTheTwoAxesResolveDifferentBuckets() async throws {
        let vm = await loadedModel()
        let counts = vm.clusters().map { $0.entries.count }
        XCTAssertEqual(counts, [3, 2, 8], "feed-order bucket sizes the divergence is calibrated on")

        let indexAxis = TimelineSpineGeometry.viewportTopFraction(
            firstVisibleIndex: Self.firstVisibleIndex, total: Self.total)
        let pointsAxis = TimelineSpineGeometry.autoTrackFraction(
            offsetMinY: Self.offsetMinY, viewport: Self.viewport, content: Self.content)

        let indexItem = try XCTUnwrap(TimelineSpineGeometry.index(forFraction: indexAxis, count: Self.total))
        let pointsItem = try XCTUnwrap(TimelineSpineGeometry.index(forFraction: pointsAxis, count: Self.total))
        XCTAssertEqual(indexItem, Self.firstVisibleIndex,
                       "the index axis must round-trip back to the top-most visible item")

        let indexBucket = StreamBucketBoundaries.bucketIndex(forItem: indexItem, clusterCounts: counts)
        let pointsBucket = StreamBucketBoundaries.bucketIndex(forItem: pointsItem, clusterCounts: counts)
        XCTAssertNotEqual(indexBucket, pointsBucket,
                          "fixture is only a regression test while the two axes name different buckets")
    }

    func test_bridgePublishesIndexAxisFraction() async throws {
        let vm = await loadedModel()
        publishScroll(vm)

        XCTAssertEqual(vm.spineScroll.fraction,
                       TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: Self.firstVisibleIndex,
                                                                 total: Self.total),
                       accuracy: 1e-9,
                       "the spine bridge publishes firstVisibleIndex/total, not the points-axis fraction")
    }

    /// Share-less publish still seeds from the top visible item (fallback path).
    func test_currentTopGroup_fallback_usesTopVisibleItemWhenSharesEmpty() async throws {
        let vm = await loadedModel()
        publishScroll(vm, shares: [])
        let topPhoto = vm.visible[Self.firstVisibleIndex]
        XCTAssertEqual(vm.currentTopGroupKey, vm.spotlightBucketKey(of: topPhoto.id),
                       "without live shares, spotlight falls back to the top-of-viewport bucket")
    }
}
