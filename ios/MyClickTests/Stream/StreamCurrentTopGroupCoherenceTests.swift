import XCTest
@testable import MyClick

/// The current-group spotlight's COHERENCE contract: the bucket the model reports as current
/// (`currentTopGroupKey`) must be the bucket that actually owns the top-of-viewport photo — the same bucket the
/// scrub label names.
///
/// WHY THIS EXISTS. `refreshCurrentTopGroup` takes a `fraction` and maps it back to an ITEM INDEX
/// (`TimelineSpineGeometry.index`). That only yields the right item if the fraction arrives on the INDEX axis
/// (`viewportTopFraction` = `firstVisibleIndex / total`) — the axis the grid publishes to the spine and the scrub
/// label reads. The call sites originally handed it the POINTS axis (`autoTrackFraction` =
/// offset / scrollable span) instead. The two axes agree only while every tile is the same height; on the real
/// masonry grid they diverge, so the label named one bucket while a different bucket lit up.
///
/// Sharing the `StreamBucketBoundaries` mapping — which the old comments cited as the guarantee — does not help:
/// both readers went through it and still disagreed, because they disagreed about the INPUT. These tests pin the
/// axis, not the mapping, so they fail if the points axis is ever reintroduced at either call site.
@MainActor
final class StreamCurrentTopGroupCoherenceTests: XCTestCase {

    private func entry(_ id: BlobID, click: ClickID, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
    }

    /// Thirteen photos on one day in three day-period buckets whose FEED-ORDER (newest-first) counts are
    /// [3, 2, 8]: an Evening burst of 3, an Afternoon pair, then a Morning run of 8. Uneven counts are the point —
    /// they are what make the bucket a photo lands in sensitive to which item index you resolve.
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

    // MARK: - Fixture geometry
    //
    // A masonry feed scrolled 1000pt down a 9200pt scrollable span, with the top-most VISIBLE item being #5:
    // the five photos above it are short cells, so few POINTS have gone by but several ITEMS have. That is the
    // ordinary case on a mixed portrait/landscape grid, and it drives the two axes apart:
    //
    //   INDEX  axis: 5 / 13            = 0.3846 → item 5  → bucket 2 (the Morning run)      ← correct
    //   POINTS axis: 1000 / 9200       = 0.1087 → item 1  → bucket 0 (the Evening burst)    ← the defect
    private static let offsetMinY: CGFloat = -1000
    private static let viewport: CGFloat = 800
    private static let content: CGFloat = 10_000
    private static let firstVisibleIndex = 5
    private static let visibleCount = 3
    private static let total = 13

    private func publishScroll(_ vm: StreamViewModel) {
        vm.gridFlushScrollPublish(offsetMinY: Self.offsetMinY,
                                  viewport: Self.viewport,
                                  content: Self.content,
                                  firstVisibleIndex: Self.firstVisibleIndex,
                                  visibleCount: Self.visibleCount,
                                  total: Self.total)
    }

    /// THE COHERENCE ASSERTION: the reported top group is the group the top-of-viewport photo actually belongs to.
    func test_currentTopGroup_isTheBucketOwningTheTopVisibleItem() async throws {
        let vm = await loadedModel()
        XCTAssertEqual(vm.visible.count, Self.total, "fixture must load all 13 photos")

        publishScroll(vm)

        let topPhoto = vm.visible[Self.firstVisibleIndex]
        XCTAssertEqual(vm.currentTopGroupKey, vm.spotlightBucketKey(of: topPhoto.id),
                       "the spotlighted bucket must be the bucket owning the top-of-viewport photo")
    }

    /// The fixture must actually DISCRIMINATE. If the two axes ever resolved to the same bucket here, the test
    /// above would pass with the defect reinstated and would be worse than no coverage at all — so pin the
    /// divergence itself.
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

    /// The founder-visible symptom: the bucket NAME and the lit photos must agree. The label reads the bridge's
    /// published fraction, so this asserts across the real wire rather than a hand-built fraction.
    func test_scrubLabel_namesTheSpotlitBucket() async throws {
        let vm = await loadedModel()
        publishScroll(vm)

        let groups = vm.clusters()
        let spotlitBucket = try XCTUnwrap(groups.firstIndex { $0.key == vm.currentTopGroupKey },
                                          "the reported top group must be one of the live buckets")
        XCTAssertEqual(vm.scrubBucketLabel(forFraction: vm.spineScroll.fraction),
                       vm.bucketLabel(groups[spotlitBucket].entries),
                       "the scrub label must name the same bucket the spotlight lights")

        // The three buckets must be distinguishable by label, else the assertion above proves nothing.
        XCTAssertEqual(Set(groups.map { vm.bucketLabel($0.entries) }).count, groups.count,
                       "Morning / Afternoon / Evening labels must be distinct for this to discriminate")
    }

    /// The bridge itself must be publishing the index axis — the axis the spotlight is now required to share.
    func test_bridgePublishesIndexAxisFraction() async throws {
        let vm = await loadedModel()
        publishScroll(vm)

        XCTAssertEqual(vm.spineScroll.fraction,
                       TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: Self.firstVisibleIndex,
                                                                 total: Self.total),
                       accuracy: 1e-9,
                       "the spine bridge publishes firstVisibleIndex/total, not the points-axis fraction")
    }
}
