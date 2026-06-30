import XCTest
import UIKit
@testable import MyClick

/// Slice 1 (Stream grid rebuild) regression tests for the custom `StreamGridLayout` + the section build.
///
/// Two pure, load-bearing pieces, exercised away from the device:
///   - the LAYOUT reads its item size + column count STRAIGHT from `StreamLayoutEstimate` off the one
///     `rungPosition` scalar (so layout and the Timeline Spine stay 1:1 — the whole reason the estimate was
///     factored out). We assert the laid-out cell frames match the estimate at the Feed floor and a zoomed rung.
///   - the SECTION build from `clusters()`: one `.feed` section at the floor, one `.bucket(BucketScrollID)`
///     section per cluster when zoomed, keyed by the same composite the eager grid uses.
///
/// Render-path-only assertions: no protocol, no RPC, no Supabase. The model is built over the in-test
/// `CountingFakeRelay` (defined in `StreamViewModelCacheTests`).
@MainActor
final class StreamGridLayoutTests: XCTestCase {

    override func setUpWithError() throws {
        AppSettings.storeStreamSide(.inbound)
        AppSettings.storeStreamHiddenClicks([])
        AppSettings.storeStreamHeartFilter(false)
        AppSettings.storeStreamUseCollectionViewGrid(false)
        // Reset the persisted zoom so a freshly-loaded model seeds at the Feed FLOOR regardless of a prior sim
        // run's stored granularity (the model seeds `zoomScale` from `AppSettings.storedStreamZoom()`).
        AppSettings.storeStreamZoom(.feed)
    }

    /// Build the custom layout attached to a sized collection view (for its bounds width) and run `prepare()`
    /// directly — the pure unit-test path that doesn't depend on a windowed view's layout lifecycle. Returns the
    /// laid-out layout so the test reads frames off it.
    private func preparedLayout(rungPosition pos: CGFloat, sectionCounts: [Int],
                                width: CGFloat = 390, height: CGFloat = 1600) -> StreamGridLayout {
        let layout = StreamGridLayout()
        layout.rungPosition = pos
        layout.sectionItemCounts = sectionCounts
        let cv = UICollectionView(frame: CGRect(x: 0, y: 0, width: width, height: height),
                                  collectionViewLayout: layout)
        _ = cv   // hold the binding so the layout keeps its `collectionView` for `prepare()`'s bounds read
        layout.prepare()
        return layout
    }

    private func entry(_ id: BlobID, click: ClickID, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1)
    }

    private func loadedModel(_ entries: [StreamEntry]) async -> StreamViewModel {
        let api = CountingFakeRelay(entries: entries)
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        return vm
    }

    // MARK: Layout item size + columns read from StreamLayoutEstimate

    /// At the Feed floor (rungPosition 0) the layout lays out ONE full-width 4:3 cell per row — the column is the
    /// collection width minus the eager grid's gutters, the height is that width / (4:3). One section of N.
    func test_layout_feedZone_isOneFullWidthColumn() {
        let width: CGFloat = 390
        let layout = preparedLayout(rungPosition: 0, sectionCounts: [3], width: width, height: 800)

        XCTAssertTrue(layout.isFeedZone, "rungPosition 0 is the Feed zone")
        let feedWidth = width - StreamView.contentHPadding * 2
        let first = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.frame.width ?? 0, feedWidth, accuracy: 0.5, "feed cell is full content width")
        XCTAssertEqual(first?.frame.height ?? 0, feedWidth * 3.0 / 4.0, accuracy: 0.5, "4:3 height from width")
        // All three cells exist, stacked.
        XCTAssertNotNil(layout.layoutAttributesForItem(at: IndexPath(item: 2, section: 0)))
        let second = layout.layoutAttributesForItem(at: IndexPath(item: 1, section: 0))
        XCTAssertGreaterThan(second?.frame.minY ?? 0, first?.frame.minY ?? 0, "rows stack downward")
    }

    /// Zoomed (rungPosition >= 1) the cell EDGE + the COLUMN count come straight from `StreamLayoutEstimate` off
    /// the same `rungPosition` the spine reads — so a laid-out thumb is exactly `cellSize(forRungPosition:...)`
    /// square and the row wraps at `columns(...)`. This is the 1:1 spine ⇄ grid contract (desyncing reintroduces
    /// the clip bugs).
    func test_layout_gridZone_cellSizeAndColumnsMatchEstimate() {
        let pos: CGFloat = 3   // a mid-ladder rung (5m) — a real contact-sheet grid
        let count = 12
        let width: CGFloat = 390
        let layout = preparedLayout(rungPosition: pos, sectionCounts: [count], width: width, height: 1200)

        XCTAssertFalse(layout.isFeedZone, "rungPosition 3 is the zoomed grid zone")
        let feedWidth = width - StreamView.contentHPadding * 2
        let expectedEdge = StreamLayoutEstimate.cellSize(forRungPosition: pos, feedWidth: feedWidth)
        let expectedCols = StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: pos)

        // Every thumb is the estimate's square edge.
        let a0 = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))
        XCTAssertEqual(a0?.frame.width ?? 0, expectedEdge, accuracy: 0.5, "thumb edge == estimate cell size")
        XCTAssertEqual(a0?.frame.height ?? 0, expectedEdge, accuracy: 0.5, "thumb is square")

        // The row wraps at `columns`: item `expectedCols` is on the next ROW (same x as item 0, greater y).
        if count > expectedCols {
            let firstOfNextRow = layout.layoutAttributesForItem(at: IndexPath(item: expectedCols, section: 0))
            XCTAssertEqual(firstOfNextRow?.frame.minX ?? -1, a0?.frame.minX ?? -2, accuracy: 0.5,
                           "the wrap lands the first cell of row 2 back at column 0's x")
            XCTAssertGreaterThan(firstOfNextRow?.frame.minY ?? 0, a0?.frame.minY ?? 0,
                                 "the wrap pushes row 2 below row 1")
            // The last cell of row 1 (item cols-1) shares row 1's y with item 0.
            let lastOfFirstRow = layout.layoutAttributesForItem(at: IndexPath(item: expectedCols - 1, section: 0))
            XCTAssertEqual(lastOfFirstRow?.frame.minY ?? -1, a0?.frame.minY ?? -2, accuracy: 0.5,
                           "the last cell of row 1 is still on row 1")
        }
    }

    /// Coarsening the rung SHRINKS the thumb and fits MORE columns — the monotonic ramp the estimate defines,
    /// observed through the laid-out frames (the buttery density transition the pinch rides).
    func test_layout_coarserRung_shrinksCellAndAddsColumns() {
        let width: CGFloat = 390
        let feedWidth = width - StreamView.contentHPadding * 2

        func edge(at pos: CGFloat) -> CGFloat {
            let layout = preparedLayout(rungPosition: pos, sectionCounts: [20], width: width)
            return layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame.width ?? 0
        }

        let fine = edge(at: 1)                                     // ~76pt
        let coarse = edge(at: CGFloat(BucketLadder.count - 1))     // ~48pt floor
        XCTAssertGreaterThan(fine, coarse, "a coarser rung shrinks the thumb")
        XCTAssertEqual(fine, StreamLayoutEstimate.cell, accuracy: 0.5)
        XCTAssertEqual(coarse, StreamLayoutEstimate.minCell, accuracy: 0.5)

        let fineCols = StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: 1)
        let coarseCols = StreamLayoutEstimate.columns(feedWidth: feedWidth,
                                                      rungPosition: CGFloat(BucketLadder.count - 1))
        XCTAssertGreaterThanOrEqual(coarseCols, fineCols, "more columns fit as the thumbs shrink")
    }

    /// An empty model lays out to a non-degenerate content size (no crash, no negative height).
    func test_layout_emptyIsSafe() {
        let layout = preparedLayout(rungPosition: 0, sectionCounts: [], width: 390, height: 800)
        XCTAssertGreaterThanOrEqual(layout.collectionViewContentSize.height, 0)
        XCTAssertNil(layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
    }

    // MARK: Section build from clusters()

    private func makeCoordinator(_ model: StreamViewModel) -> StreamGridView.Coordinator {
        let coordinator = StreamGridView.Coordinator(model: model, onPeek: { _ in }, onFocus: { _ in })
        let cv = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 800),
                                  collectionViewLayout: StreamGridLayout())
        coordinator.attach(collectionView: cv)
        coordinator.makeDataSource(for: cv)
        return coordinator
    }

    /// At the Feed floor the section model is ONE `.feed` section over `model.visible` (newest-first).
    func test_sectionModel_feedFloor_isSingleFeedSection() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-50))
        let model = await loadedModel([a, b])
        XCTAssertTrue(model.isFeedLevel, "a fresh model sits at the Feed floor")

        let coordinator = makeCoordinator(model)
        let sections = coordinator.currentSectionModel()
        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections.first?.section, .feed)
        XCTAssertEqual(sections.first?.items, model.visible.map { $0.id })
    }

    /// Zoomed, the section model is ONE `.bucket(BucketScrollID)` section per `clusters()` group, keyed by the
    /// same composite (key + head + count) the eager grid uses, newest bucket first.
    func test_sectionModel_zoomed_isBucketSectionsKeyedByComposite() async throws {
        let click = UUID()
        let day0 = Date(timeIntervalSince1970: 1_700_000_000)   // a fixed instant
        // Two photos ~hours apart so a coarse rung still buckets them apart, plus two close together.
        let p1 = entry(UUID(), click: click, at: day0)
        let p2 = entry(UUID(), click: click, at: day0.addingTimeInterval(30))      // same fine bucket as p1
        let p3 = entry(UUID(), click: click, at: day0.addingTimeInterval(4000))    // a later bucket
        let model = await loadedModel([p1, p2, p3])

        // Zoom OUT to a mid rung so the photos actually cluster into >1 bucket.
        model.setRung(3)   // 5m
        XCTAssertFalse(model.isFeedLevel, "rung 3 is zoomed")

        let coordinator = makeCoordinator(model)
        let sections = coordinator.currentSectionModel()
        let clusters = model.clusters()
        XCTAssertEqual(sections.count, clusters.count, "one section per cluster")

        for (i, cluster) in clusters.enumerated() {
            let ids = cluster.entries.map { $0.id }
            let head = cluster.entries.first!.id
            let expected = StreamGridView.Section.bucket(
                BucketScrollID(key: cluster.key, head: head, count: cluster.entries.count))
            XCTAssertEqual(sections[i].section, expected, "section \(i) keyed by the cluster composite")
            XCTAssertEqual(sections[i].items, ids, "section \(i) carries the cluster's ids in order")
        }
    }

    /// The IndexPath ⇄ BlobID mapping (used by `willDisplay` + prefetch) inverts the applied section model across
    /// MULTIPLE sections — section 1, item 0 resolves to the head of the second bucket, etc.
    func test_indexPathMapping_acrossSections() async throws {
        let click = UUID()
        let day0 = Date(timeIntervalSince1970: 1_700_000_000)
        let p1 = entry(UUID(), click: click, at: day0)
        let p2 = entry(UUID(), click: click, at: day0.addingTimeInterval(4000))
        let model = await loadedModel([p1, p2])
        model.setRung(3)
        let coordinator = makeCoordinator(model)
        coordinator.rebuildSnapshot(animatingDifferences: false)

        let sections = coordinator.currentSections()
        XCTAssertGreaterThanOrEqual(sections.count, 1)
        for (s, sec) in sections.enumerated() {
            for (i, id) in sec.items.enumerated() {
                XCTAssertEqual(coordinator.blobID(at: IndexPath(item: i, section: s)), id,
                               "blobID(at:) inverts the section model at [\(s),\(i)]")
            }
        }
        // Out-of-range is nil, never a crash.
        XCTAssertNil(coordinator.blobID(at: IndexPath(item: 999, section: 0)))
        XCTAssertNil(coordinator.blobID(at: IndexPath(item: 0, section: 999)))
    }
}
