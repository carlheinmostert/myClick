import XCTest
import UIKit
@testable import MyClick

/// Slice 1 (Stream grid rebuild) regression tests for the custom `StreamGridLayout` + the section build.
///
/// Two pure, load-bearing pieces, exercised away from the device:
///   - the LAYOUT reads its item size + column count STRAIGHT from `StreamLayoutEstimate` off the one
///     `rungPosition` scalar (so layout and the Timeline Spine stay 1:1 — the whole reason the estimate was
///     factored out). We assert the laid-out cell frames match the estimate at the Feed floor and a zoomed rung,
///     and that the zoomed grid is ONE CONTINUOUS RUN — full interior rows, no header supplementary, no section gap.
///   - the SECTION build: ONE continuous `.feed` section over the whole feed at BOTH the floor and zoomed (bucket
///     boundaries no longer drive UICollectionView sections; the cluster COUNTS stay available via `clusters()`).
///
/// Render-path-only assertions: no protocol, no RPC, no Supabase. The model is built over the in-test
/// `CountingFakeRelay` (defined in `StreamViewModelCacheTests`).
@MainActor
final class StreamGridLayoutTests: XCTestCase {

    override func setUpWithError() throws {
        AppSettings.storeStreamSide(.inbound)
        AppSettings.storeStreamHiddenClicks([])
        AppSettings.storeStreamHeartFilter(false)
        // Reset the persisted zoom so a freshly-loaded model seeds at the Feed FLOOR regardless of a prior sim
        // run's stored granularity (the model seeds `zoomScale` from `AppSettings.storedStreamZoom()`).
        AppSettings.storeStreamZoom(.feed)
    }

    /// A tiny diffable data source we keep alive for the layout tests — the layout now derives its section / item
    /// structure STRAIGHT from the collection view's data source (the overlap-bug fix), so a unit test must vend
    /// real sections / items rather than push the old external `sectionItemCounts` array. Section + item ids are
    /// just `Int`s (the layout reads only the COUNTS, not the photos). Held so it isn't deallocated.
    private var heldDataSource: UICollectionViewDiffableDataSource<Int, Int>?

    /// Build the custom layout attached to a sized collection view that VENDS `sectionCounts` through a real
    /// diffable data source (matching production, where `prepare()` reads `numberOfSections` /
    /// `numberOfItems(inSection:)`), then run `prepare()`. `feedZone` sets the layout's applied structural zone
    /// (Feed vs grid) the same way the production apply sites do. Returns the laid-out layout so the test reads
    /// frames off it.
    private func preparedLayout(rungPosition pos: CGFloat, sectionCounts: [Int], feedZone: Bool? = nil,
                                staleSectionItemCounts: [Int]? = nil,
                                width: CGFloat = 390, height: CGFloat = 1600) -> StreamGridLayout {
        let layout = StreamGridLayout()
        layout.rungPosition = pos
        // Default the structural zone from the rung the same way the caller would commit it on an apply (Feed at
        // pos 0, grid above) unless the test pins it explicitly.
        layout.appliedIsFeedZone = feedZone ?? (pos < 1)
        // Optionally POISON the deprecated external array so it disagrees with what the data source vends — the
        // mid-re-grain desync that caused the device overlap. The layout must IGNORE it (it lays out from the
        // data source), so the laid-out frames are unaffected.
        if let stale = staleSectionItemCounts { layout.sectionItemCounts = stale }
        let cv = UICollectionView(frame: CGRect(x: 0, y: 0, width: width, height: height),
                                  collectionViewLayout: layout)
        // A trivial cell registration so the data source is well-formed; the layout tests never display cells.
        let cellReg = UICollectionView.CellRegistration<UICollectionViewCell, Int> { _, _, _ in }
        let source = UICollectionViewDiffableDataSource<Int, Int>(collectionView: cv) { cv, indexPath, id in
            cv.dequeueConfiguredReusableCell(using: cellReg, for: indexPath, item: id)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
        var nextItem = 0
        for (section, count) in sectionCounts.enumerated() {
            snapshot.appendSections([section])
            let ids = (0..<max(0, count)).map { _ -> Int in defer { nextItem += 1 }; return nextItem }
            snapshot.appendItems(ids, toSection: section)
        }
        source.applySnapshotUsingReloadData(snapshot)   // synchronous commit — numberOfSections reads through now
        heldDataSource = source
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

    /// At the Feed floor (rungPosition 0) the layout lays out ONE full-width cell per row. With NO aspect provider
    /// installed (the helper's default), an unknown aspect falls back to a 1:1 SQUARE (the true-aspect crop-relax
    /// fallback) — NOT the old forced 4:3. The full-width + stacked-rows contract is unchanged.
    func test_layout_feedZone_isOneFullWidthColumn() {
        let width: CGFloat = 390
        let layout = preparedLayout(rungPosition: 0, sectionCounts: [3], width: width, height: 800)

        XCTAssertTrue(layout.isFeedZone, "rungPosition 0 is the Feed zone")
        let feedWidth = width - StreamView.contentHPadding * 2
        let first = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.frame.width ?? 0, feedWidth, accuracy: 0.5, "feed cell is full content width")
        // No aspect provider => 1:1 fallback (true-aspect crop-relax: 1-up is NO forced 4:3; an unknown-aspect
        // photo is a square until its first decrypt records the real shape).
        XCTAssertEqual(first?.frame.height ?? 0, feedWidth, accuracy: 0.5, "unknown aspect => 1:1 square fallback")
        // All three cells exist, stacked.
        XCTAssertNotNil(layout.layoutAttributesForItem(at: IndexPath(item: 2, section: 0)))
        let second = layout.layoutAttributesForItem(at: IndexPath(item: 1, section: 0))
        XCTAssertGreaterThan(second?.frame.minY ?? 0, first?.frame.minY ?? 0, "rows stack downward")
    }

    /// JUSTIFIED near-square grid (build-1060+): the >=3-column zone packs `K = round(continuousColumns)` columns
    /// whose WIDTH row-fills the content (a justified grid, no right gutter) and whose HEIGHT is the continuous
    /// `cellSize` size ramp the spine reads. The thumbs are near-square (width within ~10% of height), the row
    /// wraps at `K`, the rightmost cell flushes to the content edge, and nothing overflows. (This replaces the old
    /// `edge == cellSize` square assertion: see the report — a continuous column count with EXACT-square cells is
    /// geometrically impossible without overlap, so the square zone is the overlap-free justified approximation.)
    func test_layout_gridZone_cellSizeAndColumnsMatchEstimate() {
        let pos: CGFloat = 9.5   // a coarse position inside the >=3-column justified zone (log-linear ramp, #606)
        let count = 12
        let width: CGFloat = 390
        let layout = preparedLayout(rungPosition: pos, sectionCounts: [count], width: width, height: 1200)

        XCTAssertFalse(layout.isFeedZone, "rungPosition 9.5 is the zoomed grid zone")
        let feedWidth = width - StreamView.contentHPadding * 2
        let spacing = StreamLayoutEstimate.cellSpacing
        // The grid packs `K = round(continuousColumns)` columns (the midpoint-flip column count).
        let c = StreamLayoutEstimate.continuousColumns(feedWidth: feedWidth, rungPosition: pos)
        let k = max(3, Int(c.rounded()))
        let expectedW = (feedWidth - CGFloat(k - 1) * spacing) / CGFloat(k)
        let expectedH = StreamLayoutEstimate.cellSize(forRungPosition: pos, feedWidth: feedWidth)

        let a0 = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))
        XCTAssertEqual(a0?.frame.width ?? 0, expectedW, accuracy: 0.5, "cell width row-fills across K columns")
        XCTAssertEqual(a0?.frame.height ?? 0, expectedH, accuracy: 0.5, "cell height is the continuous size ramp")
        // Near-square: width within 10% of height (the justified band's aspect tolerance).
        let aspect = (a0?.frame.width ?? 1) / (a0?.frame.height ?? 1)
        XCTAssertGreaterThan(aspect, 0.9, "thumb is near-square (not too tall)")
        XCTAssertLessThan(aspect, 1.1, "thumb is near-square (not too wide)")

        // The row wraps at `K`: item `K` is on the next ROW (same x as item 0, greater y).
        if count > k {
            let firstOfNextRow = layout.layoutAttributesForItem(at: IndexPath(item: k, section: 0))
            XCTAssertEqual(firstOfNextRow?.frame.minX ?? -1, a0?.frame.minX ?? -2, accuracy: 0.5,
                           "the wrap lands the first cell of row 2 back at column 0's x")
            XCTAssertGreaterThan(firstOfNextRow?.frame.minY ?? 0, a0?.frame.minY ?? 0,
                                 "the wrap pushes row 2 below row 1")
            // The last cell of row 1 (item K-1) shares row 1's y with item 0 AND flushes to the content edge.
            let lastOfFirstRow = layout.layoutAttributesForItem(at: IndexPath(item: k - 1, section: 0))
            XCTAssertEqual(lastOfFirstRow?.frame.minY ?? -1, a0?.frame.minY ?? -2, accuracy: 0.5,
                           "the last cell of row 1 is still on row 1")
            XCTAssertEqual(lastOfFirstRow?.frame.maxX ?? 0, StreamView.contentHPadding + feedWidth, accuracy: 0.5,
                           "the rightmost cell flushes to the content edge (justified, no gutter, no overflow)")
        }
    }

    /// Coarsening the rung SHRINKS the thumb and fits MORE columns — the monotonic ramp the estimate defines,
    /// observed through the laid-out frames (the buttery density transition the pinch rides). The cell HEIGHT is
    /// the continuous `cellSize` size ramp (the perceived size, byte-identical to the ramp endpoints 76 / 48); the
    /// WIDTH row-fills the justified grid, so the height is the right axis to read the size ramp off.
    func test_layout_coarserRung_shrinksCellAndAddsColumns() {
        let width: CGFloat = 390
        let feedWidth = width - StreamView.contentHPadding * 2

        func cellHeight(at pos: CGFloat) -> CGFloat {
            let layout = preparedLayout(rungPosition: pos, sectionCounts: [20], width: width)
            return layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame.height ?? 0
        }

        // Two positions inside the justified >=3-column zone (log-linear ramp, #606): the cell height reads the
        // continuous size ramp, and the coarsest position lands exactly on the ~48pt floor.
        let finePos: CGFloat = 9.5
        let fine = cellHeight(at: finePos)
        let coarse = cellHeight(at: CGFloat(BucketLadder.count - 1))     // ~48pt floor
        XCTAssertGreaterThan(fine, coarse, "a coarser rung shrinks the thumb")
        XCTAssertEqual(fine, StreamLayoutEstimate.cellSize(forRungPosition: finePos, feedWidth: feedWidth),
                       accuracy: 0.5, "the laid-out height reads the continuous size ramp")
        XCTAssertEqual(coarse, StreamLayoutEstimate.minCell, accuracy: 0.5)

        let fineCols = StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: finePos)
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

    // MARK: The overlap-bug fix — the attribute set covers the data source's vended items, with NO overlap

    /// Assert that EVERY item the data source vends has a non-nil attribute (the layout never leaves a vended
    /// cell without a frame — the root of the device overlap bug) AND that no two item frames intersect (cells
    /// never pile up). Runs over an explicit `sectionCounts` shape laid out at `pos`.
    private func assertCoversAndNoOverlap(rungPosition pos: CGFloat, sectionCounts: [Int],
                                          feedZone: Bool? = nil, file: StaticString = #filePath,
                                          line: UInt = #line) {
        let layout = preparedLayout(rungPosition: pos, sectionCounts: sectionCounts, feedZone: feedZone)
        var frames: [CGRect] = []
        for (section, count) in sectionCounts.enumerated() {
            for item in 0..<count {
                let attrs = layout.layoutAttributesForItem(at: IndexPath(item: item, section: section))
                XCTAssertNotNil(attrs, "every vended item must have an attribute — [\(section),\(item)] had none",
                                file: file, line: line)
                if let f = attrs?.frame { frames.append(f) }
            }
        }
        // No two item frames overlap. O(n^2) is fine for the small page-ish counts these tests use.
        for i in 0..<frames.count {
            for j in (i + 1)..<frames.count {
                XCTAssertFalse(frames[i].intersects(frames[j]),
                               "item frames \(i) and \(j) overlap (\(frames[i]) vs \(frames[j]))",
                               file: file, line: line)
            }
        }
    }

    /// FEED snapshot: one section of N full-width rows — every item has a frame, none overlap.
    func test_layout_feed_coversAllItems_noOverlap() {
        assertCoversAndNoOverlap(rungPosition: 0, sectionCounts: [6])
    }

    /// ZOOMED multi-bucket snapshot: several bucket sections of varying counts at a real grid rung — every vended
    /// thumb has a frame and no two thumbs (across rows OR across sections) intersect. This is the exact shape a
    /// re-grain produces; the fix (laying out from the data source) is what guarantees full coverage here.
    func test_layout_zoomedMultiBucket_coversAllItems_noOverlap() {
        assertCoversAndNoOverlap(rungPosition: 3, sectionCounts: [7, 1, 13, 4], feedZone: false)
    }

    /// THE TRANSITION DESYNC the device repro caught (the assert/overlap crash): the layout is in the FEED zone
    /// (`appliedIsFeedZone == true`, flipped the instant `rebuildSnapshot` commits the new snapshot) while the
    /// data source STILL vends the OLD MULTI-BUCKET sections — because the diffable `apply(...)` is asynchronous,
    /// so for one runloop tick the Feed zone is laid out over a 2+-section data source. The old `prepareFeedZone`
    /// laid out section 0 ONLY, leaving every item in sections >= 1 with NO attribute; they fell back to the
    /// origin and piled up (the overlap, fail-loud as the prepare assert in DEBUG). The fix iterates ALL vended
    /// sections in the feed block, so every vended item gets a full-width feed frame and none overlap — even mid
    /// transition. Feed zone + a [4, 3, 5] data source is exactly that window.
    func test_layout_feedZone_multiSectionDataSource_coversAllItems_noOverlap() {
        // rungPosition 0 (Feed sizing) but the data source has THREE sections — the transient apply window.
        assertCoversAndNoOverlap(rungPosition: 0, sectionCounts: [4, 3, 5], feedZone: true)
    }

    /// The symmetric tail of the same desync: the layout is in the FEED zone over a multi-section data source,
    /// and EVERY vended item — including those in sections >= 1 — must lay out as a full-width 4:3 feed row (the
    /// old code only reached section 0). Assert an item deep in the LAST section has a full-width feed frame, so
    /// no item silently fell back to the origin.
    func test_layout_feedZone_multiSection_lastSectionItemIsFullWidthRow() {
        let width: CGFloat = 390
        let layout = preparedLayout(rungPosition: 0, sectionCounts: [4, 3, 5], feedZone: true, width: width)
        let feedWidth = width - StreamView.contentHPadding * 2
        // An item in the LAST section (section 2) must have a full-width feed attribute, not a nil/origin fallback.
        let deep = layout.layoutAttributesForItem(at: IndexPath(item: 4, section: 2))
        XCTAssertNotNil(deep, "an item in a later section must still get a feed frame in the transition window")
        XCTAssertEqual(deep?.frame.width ?? 0, feedWidth, accuracy: 0.5, "later-section item is a full-width feed row")
        // No aspect provider => 1:1 fallback (true-aspect crop-relax; not the old forced 4:3).
        XCTAssertEqual(deep?.frame.height ?? 0, feedWidth, accuracy: 0.5, "and a 1:1 square fallback like every feed row")
        // It sits BELOW all of section 0's and section 1's rows (one continuous flat run, newest-first order).
        let firstRow = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))
        XCTAssertGreaterThan(deep?.frame.minY ?? 0, firstRow?.frame.minY ?? 0,
                             "later sections stack below earlier ones in the flat feed run")
    }

    /// THE DESYNC GUARD itself: even when the STALE external `sectionItemCounts` array disagrees with what the
    /// data source actually vends (the exact mid-re-grain desync that caused the device overlap), the layout —
    /// which now reads the data source, not that array — still gives every vended item a frame with no overlap.
    func test_layout_staleSectionItemCounts_doesNotDesync() {
        // Data source vends [5, 8] (13 items); the external array is poisoned with a single-section [99] shape
        // that matches NOTHING the data source vends. The layout must ignore the array entirely.
        let layout = preparedLayout(rungPosition: 3, sectionCounts: [5, 8], feedZone: false,
                                    staleSectionItemCounts: [99])
        var frames: [CGRect] = []
        for (section, count) in [5, 8].enumerated() {
            for item in 0..<count {
                let attrs = layout.layoutAttributesForItem(at: IndexPath(item: item, section: section))
                XCTAssertNotNil(attrs, "vended item [\(section),\(item)] must have a frame despite the stale array")
                if let f = attrs?.frame { frames.append(f) }
            }
        }
        for i in 0..<frames.count {
            for j in (i + 1)..<frames.count {
                XCTAssertFalse(frames[i].intersects(frames[j]), "no overlap despite stale sectionItemCounts")
            }
        }
        // And the poisoned array's phantom items were NEVER laid out — section 0 only has the 5 vended items, so
        // item 20 (which the [99] array would have produced) has no attribute. We lay out the data source, not it.
        XCTAssertNil(layout.layoutAttributesForItem(at: IndexPath(item: 20, section: 0)),
                     "the stale array's extra items are not laid out — only what the data source vends")
    }

    // MARK: Continuous single-run grid — no bucket sections, no header supplementary, no ragged interior rows

    /// The zoomed square zone is ONE CONTINUOUS RUN: `ceil(total / k)` rows, every row except possibly the last is
    /// FULL (no ragged interior row, no empty cell), nothing overlaps, nothing overflows the content width. `total`
    /// is deliberately NOT a multiple of `k` so the last row is partial (the only allowed non-full row).
    func test_layout_gridZone_continuousRun_fullInteriorRows_noRaggedGap() {
        let width: CGFloat = 390
        let feedWidth = width - StreamView.contentHPadding * 2
        let pos: CGFloat = 9.5   // the >=3-column justified square zone
        let total = 14
        let layout = preparedLayout(rungPosition: pos, sectionCounts: [total], feedZone: false,
                                    width: width, height: 2000)
        let c = StreamLayoutEstimate.continuousColumns(feedWidth: feedWidth, rungPosition: pos)
        let k = max(3, Int(c.rounded()))
        let expectedRows = (total + k - 1) / k

        // Bucket cells by their (rounded) top-Y = the row. Cells in a row share an exact y, so integer rounding is safe.
        var rowCounts: [Int: Int] = [:]
        var frames: [CGRect] = []
        for item in 0..<total {
            let f = layout.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.frame
            XCTAssertNotNil(f, "every item in the continuous run has a frame")
            guard let f else { continue }
            frames.append(f)
            rowCounts[Int(f.minY.rounded()), default: 0] += 1
        }
        XCTAssertEqual(rowCounts.count, expectedRows, "exactly ceil(total/k) rows — one continuous run")
        let orderedRows = rowCounts.keys.sorted()
        for y in orderedRows.dropLast() {
            XCTAssertEqual(rowCounts[y], k, "every interior row is FULL — no ragged interior row, no empty cell")
        }
        let lastRow = rowCounts[orderedRows.last!]!
        XCTAssertGreaterThanOrEqual(lastRow, 1)
        XCTAssertLessThanOrEqual(lastRow, k, "the last row holds 1...k items")

        // No overflow past the content gutters.
        let left = StreamView.contentHPadding, right = StreamView.contentHPadding + feedWidth
        for f in frames {
            XCTAssertGreaterThanOrEqual(f.minX, left - 0.5, "no cell before the content-left gutter")
            XCTAssertLessThanOrEqual(f.maxX, right + 0.5, "no cell past the content-right gutter")
        }
        // No two cells overlap.
        for i in 0..<frames.count {
            for j in (i + 1)..<frames.count {
                XCTAssertFalse(frames[i].intersects(frames[j]), "continuous-run cells \(i),\(j) overlap")
            }
        }
    }

    /// The layout treats MULTIPLE vended sections (the transient apply window) as ONE uninterrupted run — a section
    /// boundary injects NO header line and NO gap. Proven by geometry: vending [5, 7] yields the SAME frames as
    /// vending [12] (the section seam at global index 5 lands exactly where the 6th cell of a single 12-run sits).
    func test_layout_gridZone_multiSection_isOneContinuousRun_noSectionGap() {
        let width: CGFloat = 390
        let pos: CGFloat = 9.5
        let split = preparedLayout(rungPosition: pos, sectionCounts: [5, 7], feedZone: false,
                                   width: width, height: 2000)
        let single = preparedLayout(rungPosition: pos, sectionCounts: [12], feedZone: false,
                                    width: width, height: 2000)
        // The section seam: section 1's item 0 is global index 5 — it must sit exactly where single-run item 5 does.
        let seam = split.layoutAttributesForItem(at: IndexPath(item: 0, section: 1))!.frame
        let ref = single.layoutAttributesForItem(at: IndexPath(item: 5, section: 0))!.frame
        XCTAssertEqual(seam.minX, ref.minX, accuracy: 0.5, "section seam continues the single continuous run (x)")
        XCTAssertEqual(seam.minY, ref.minY, accuracy: 0.5,
                       "section seam continues the single continuous run (y) — no section gap, no header band")
        // And every split item matches its single-run global-index frame (a full geometric equivalence).
        let flat: [(section: Int, item: Int)] =
            (0..<5).map { (0, $0) } + (0..<7).map { (1, $0) }
        for (global, sp) in flat.enumerated() {
            let a = split.layoutAttributesForItem(at: IndexPath(item: sp.item, section: sp.section))!.frame
            let b = single.layoutAttributesForItem(at: IndexPath(item: global, section: 0))!.frame
            XCTAssertEqual(a, b, "split item \(sp) == single-run item \(global) — no section-induced offset")
        }
    }

    /// The continuous grid vends NO supplementary views: the legacy bucket-header kind never resolves, and
    /// `layoutAttributesForElements(in:)` returns ONLY cell attributes (no supplementary in the visible rect).
    func test_layout_hasNoSupplementaryHeaders() {
        let layout = preparedLayout(rungPosition: 3, sectionCounts: [6, 4], feedZone: false,
                                    width: 390, height: 1600)
        // The removed bucket-header supplementary kind must never resolve to an attribute.
        XCTAssertNil(layout.layoutAttributesForSupplementaryView(
            ofKind: "stream-grid-bucket-header", at: IndexPath(item: 0, section: 0)),
            "the continuous grid vends no bucket-header supplementary")
        // Every attribute in the visible rect is a plain CELL — never a supplementary header.
        let all = layout.layoutAttributesForElements(in: CGRect(x: 0, y: 0, width: 390, height: 4000)) ?? []
        XCTAssertFalse(all.isEmpty, "the visible rect has cells")
        for a in all {
            XCTAssertNil(a.representedElementKind,
                         "no supplementary header in the continuous grid — every attribute is a plain cell")
            XCTAssertEqual(a.representedElementCategory, .cell)
        }
    }

    // MARK: True-aspect crop-relax — the <=2-column zones read the per-photo aspect (cached => true on first paint)

    /// Build a layout with a per-photo aspect provider installed (the Coordinator does this in production from the
    /// model's persisted display-cache aspect). `aspects` maps a FLAT item index (across the single section) to a
    /// `w/h` aspect; an absent index returns nil (the layout falls back to 1:1). Lays out at `pos` over one
    /// section of `count` items.
    private func preparedAspectLayout(rungPosition pos: CGFloat, count: Int, feedZone: Bool? = nil,
                                      aspects: [Int: CGFloat], width: CGFloat = 390,
                                      height: CGFloat = 2400) -> StreamGridLayout {
        let layout = StreamGridLayout()
        layout.rungPosition = pos
        layout.appliedIsFeedZone = feedZone ?? (pos < 1)
        let cv = UICollectionView(frame: CGRect(x: 0, y: 0, width: width, height: height),
                                  collectionViewLayout: layout)
        let cellReg = UICollectionView.CellRegistration<UICollectionViewCell, Int> { _, _, _ in }
        let source = UICollectionViewDiffableDataSource<Int, Int>(collectionView: cv) { cv, indexPath, id in
            cv.dequeueConfiguredReusableCell(using: cellReg, for: indexPath, item: id)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
        snapshot.appendSections([0])
        snapshot.appendItems(Array(0..<count), toSection: 0)
        source.applySnapshotUsingReloadData(snapshot)
        heldDataSource = source
        // Install the aspect provider keyed by the item index (single section). The provider IS the layout's only
        // window onto the per-photo aspect (resolving IndexPath -> the persisted display-cache aspect in prod).
        layout.aspectProvider = { indexPath in aspects[indexPath.item] }
        layout.prepare()
        return layout
    }

    /// 1-up (Feed zone): each photo is a full-width TRUE-ASPECT cell — a portrait is taller than a landscape, NO
    /// forced 4:3. A photo with a KNOWN aspect lays out true on the FIRST paint (the cached-aspect path), so a
    /// relaunch with warmed aspects paints correctly with no reflow.
    func test_feed1Up_trueAspect_portraitTallerThanLandscape() {
        let width: CGFloat = 390
        let feedWidth = width - StreamView.contentHPadding * 2
        // item 0 = 3:4 portrait (w/h 0.75), item 1 = 3:2 landscape (w/h 1.5).
        let layout = preparedAspectLayout(rungPosition: 0, count: 2, feedZone: true,
                                          aspects: [0: 0.75, 1: 1.5], width: width)
        let portrait = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))
        let landscape = layout.layoutAttributesForItem(at: IndexPath(item: 1, section: 0))
        XCTAssertEqual(portrait?.frame.width ?? 0, feedWidth, accuracy: 0.5, "1-up is full content width")
        XCTAssertEqual(landscape?.frame.width ?? 0, feedWidth, accuracy: 0.5, "1-up is full content width")
        // height = width / aspect: portrait 0.75 => taller; landscape 1.5 => shorter. NO 4:3 (which would be equal).
        XCTAssertEqual(portrait?.frame.height ?? 0, feedWidth / 0.75, accuracy: 0.5, "portrait true-aspect height")
        XCTAssertEqual(landscape?.frame.height ?? 0, feedWidth / 1.5, accuracy: 0.5, "landscape true-aspect height")
        XCTAssertGreaterThan(portrait?.frame.height ?? 0, landscape?.frame.height ?? 0,
                             "the portrait is TALLER than the landscape (true aspect, not forced 4:3)")
    }

    /// 1-up with an UNKNOWN aspect (never-yet-decrypted photo) falls back to a 1:1 SQUARE — full-width, height ==
    /// width. The single cell relayouts to true-aspect when its first decrypt records the aspect.
    func test_feed1Up_unknownAspect_fallsBackToSquare() {
        let width: CGFloat = 390
        let feedWidth = width - StreamView.contentHPadding * 2
        let layout = preparedAspectLayout(rungPosition: 0, count: 1, feedZone: true, aspects: [:], width: width)
        let cell = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))
        XCTAssertEqual(cell?.frame.width ?? 0, feedWidth, accuracy: 0.5)
        XCTAssertEqual(cell?.frame.height ?? -1, feedWidth, accuracy: 0.5, "unknown aspect => 1:1 square fallback")
    }

    /// 2-UP (the masonry zone): the layout reaches 2 columns at the FINEST grid position (rungPosition 1 with the
    /// ~76pt cell yields many cols on a 390pt screen, so we force a coarse-but-2-col case by picking a rung where
    /// `columns == 2`). We assert: two columns, each cell `colWidth x (colWidth/aspect)`, a tall portrait pushes
    /// its column down so the next cell lands in the OTHER (shorter) column, and NO two cells overlap.
    func test_2Up_masonry_staggeredTrueAspect_noOverlap() {
        let width: CGFloat = 390
        let feedWidth = width - StreamView.contentHPadding * 2
        // Find a rungPosition whose column count is exactly 2 (the 2-up zone the threshold targets).
        let pos = rungPositionForColumns(2, feedWidth: feedWidth)
        let spacing = StreamLayoutEstimate.cellSpacing
        let colWidth = (feedWidth - spacing) / 2
        // item 0 tall portrait (0.5 => height 2x colWidth), 1 + 2 + 3 landscapes (1.6 => short).
        let aspects: [Int: CGFloat] = [0: 0.5, 1: 1.6, 2: 1.6, 3: 1.6]
        let layout = preparedAspectLayout(rungPosition: pos, count: 4, feedZone: false,
                                          aspects: aspects, width: width)
        XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: pos), 2,
                       "the chosen rung is the 2-up zone")
        let c0 = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))!
        let c1 = layout.layoutAttributesForItem(at: IndexPath(item: 1, section: 0))!
        let c2 = layout.layoutAttributesForItem(at: IndexPath(item: 2, section: 0))!
        let c3 = layout.layoutAttributesForItem(at: IndexPath(item: 3, section: 0))!
        // Each cell is colWidth wide, true-aspect tall.
        XCTAssertEqual(c0.frame.width, colWidth, accuracy: 0.5, "masonry cell == column width")
        XCTAssertEqual(c0.frame.height, colWidth / 0.5, accuracy: 0.5, "portrait true-aspect height (tall)")
        XCTAssertEqual(c1.frame.height, colWidth / 1.6, accuracy: 0.5, "landscape true-aspect height (short)")
        // Two columns: items 0 and 1 are side by side (left + right), same top y.
        XCTAssertEqual(c0.frame.minY, c1.frame.minY, accuracy: 0.5, "the first two cells share row-top")
        XCTAssertLessThan(c0.frame.minX, c1.frame.minX, "item 0 is the left column, item 1 the right")
        // STAGGER: item 0 is a tall portrait, so the LEFT column is now taller; the next cell (item 2) lands in
        // the RIGHT column (the shorter one), UNDER item 1 — not under the tall portrait.
        XCTAssertEqual(c2.frame.minX, c1.frame.minX, accuracy: 0.5, "item 2 goes into the shorter (right) column")
        XCTAssertGreaterThan(c2.frame.minY, c1.frame.minY, "item 2 stacks below item 1 in the right column")
        // No two cells overlap.
        let frames = [c0, c1, c2, c3].map { $0.frame }
        for i in 0..<frames.count {
            for j in (i + 1)..<frames.count {
                XCTAssertFalse(frames[i].intersects(frames[j]), "masonry cells \(i),\(j) must not overlap")
            }
        }
    }

    /// THE >=3-column grid IGNORES the aspect provider: even with portrait/landscape aspects recorded, every thumb
    /// stays a UNIFORM near-square tile at >=3 columns (the threshold: relax to true-aspect masonry ONLY at <=2).
    /// The cells are the justified width × the size-ramp height, identical for every item regardless of its
    /// recorded aspect — pinning that the square zone never consults the aspect provider.
    func test_3UpOrTighter_staysUniformSquare_ignoringAspect() {
        let width: CGFloat = 390
        let feedWidth = width - StreamView.contentHPadding * 2
        // A coarse rung with >=3 columns.
        let pos = CGFloat(BucketLadder.count - 1)
        XCTAssertGreaterThanOrEqual(StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: pos), 3,
                                    "the coarsest rung is a >=3-column grid")
        let spacing = StreamLayoutEstimate.cellSpacing
        let k = max(3, Int(StreamLayoutEstimate.continuousColumns(feedWidth: feedWidth, rungPosition: pos).rounded()))
        let expectedW = (feedWidth - CGFloat(k - 1) * spacing) / CGFloat(k)
        let expectedH = StreamLayoutEstimate.cellSize(forRungPosition: pos, feedWidth: feedWidth)
        let layout = preparedAspectLayout(rungPosition: pos, count: 6, feedZone: false,
                                          aspects: [0: 0.5, 1: 1.8, 2: 0.6], width: width)
        for item in 0..<6 {
            let a = layout.layoutAttributesForItem(at: IndexPath(item: item, section: 0))
            XCTAssertEqual(a?.frame.width ?? 0, expectedW, accuracy: 0.5,
                           "thumb \(item) stays the uniform justified width despite a recorded aspect")
            XCTAssertEqual(a?.frame.height ?? 0, expectedH, accuracy: 0.5,
                           "thumb \(item) stays the uniform ramp height at >=3 columns despite a recorded aspect")
        }
    }

    /// Find a rungPosition whose column count is `target`. The 2-up zone lives in the FEED-APPROACH band — rung 1
    /// (so `appliedIsFeedZone == false`, a real grid zone) at a position in [0.5, 1.0) where the cell has grown
    /// past the ~76pt finest grid cell toward feed-width, so only 2 columns fit. We scan that band finely (the
    /// grid zone proper, pos >= 1, only ever yields >=3 columns on a phone-width screen, so 2-up is reachable
    /// ONLY here — exactly the intermediate density the 2-up threshold targets).
    private func rungPositionForColumns(_ target: Int, feedWidth: CGFloat) -> CGFloat {
        // Scan the whole reachable continuous range finely; return the first position whose column count matches.
        var pos: CGFloat = 0.5
        while pos < CGFloat(BucketLadder.count - 1) {
            if StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: pos) == target { return pos }
            pos += 0.01
        }
        return 0.7   // a sane 2-up fallback (should not be hit on standard widths)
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

    /// Zoomed, the section model is ONE continuous `.feed` section over the whole visible feed — bucket boundaries
    /// no longer split the collection view into per-cluster sections (that drove the header lines + ragged rows).
    /// The per-bucket cluster COUNTS are NOT lost: they stay computable via `model.clusters()` and partition the
    /// continuous run exactly, ready to feed the spine ticks + scrub label via `StreamBucketBoundaries` (later tasks).
    func test_sectionModel_zoomed_isSingleContinuousSection_clusterCountsStillAvailable() async throws {
        let click = UUID()
        // Built in the LOCAL calendar so the day-period bucketing is deterministic regardless of timezone: two
        // Morning photos + one Afternoon photo ⇒ two day-period buckets.
        let cal = Calendar.current
        let morning = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 8))!
        let p1 = entry(UUID(), click: click, at: morning)
        let p2 = entry(UUID(), click: click, at: morning.addingTimeInterval(30))            // same Morning bucket as p1
        let p3 = entry(UUID(), click: click, at: morning.addingTimeInterval(6 * 3600))      // 14:00 — Afternoon bucket
        let model = await loadedModel([p1, p2, p3])

        // Zoom OUT to a mid rung so the photos actually cluster into >1 bucket.
        model.setRung(3)   // 5m
        XCTAssertFalse(model.isFeedLevel, "rung 3 is zoomed")

        let coordinator = makeCoordinator(model)
        let sections = coordinator.currentSectionModel()
        XCTAssertEqual(sections.count, 1, "zoomed is ONE continuous section — buckets no longer drive sections")
        XCTAssertEqual(sections.first?.section, .feed)
        XCTAssertEqual(sections.first?.items, model.visible.map { $0.id },
                       "the one section carries the whole feed in order")

        // The bucket boundary data is NOT lost — the cluster counts are still computable for the spine / scrub.
        let clusterCounts = model.clusters().map { $0.entries.count }
        XCTAssertGreaterThan(clusterCounts.count, 1, "the feed still buckets into >1 cluster at rung 3")
        XCTAssertEqual(clusterCounts.reduce(0, +), model.visible.count,
                       "the cluster counts partition exactly the continuous run (StreamBucketBoundaries input)")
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

    /// #608 — `clusters()` is memoized on the visible id order (it is read several times per SwiftUI render
    /// during a scroll). The memo must be TRANSPARENT: identical results for an unchanged feed, and a fresh
    /// grouping the moment the visible set changes (the id array is the complete cache key).
    func test_clustersMemo_isTransparentAndInvalidatesOnVisibleChange() async throws {
        let clickA = UUID(), clickB = UUID()
        let day0 = Date(timeIntervalSince1970: 1_700_000_000)
        let p1 = entry(UUID(), click: clickA, at: day0)
        let p2 = entry(UUID(), click: clickA, at: day0.addingTimeInterval(60))
        let p3 = entry(UUID(), click: clickB, at: day0.addingTimeInterval(9000))
        let model = await loadedModel([p1, p2, p3])
        model.setRung(3)   // zoomed — clusters() active

        let first = model.clusters()
        let second = model.clusters()
        XCTAssertEqual(first.map { $0.key }, second.map { $0.key },
                       "repeated reads of an unchanged feed return the same grouping")
        XCTAssertEqual(first.map { $0.entries.map(\.id) }, second.map { $0.entries.map(\.id) })

        // Hide clickB — `visible` shrinks, the id key changes, and the grouping recomputes (no stale memo).
        model.toggleHidden(clickB)
        let afterHide = model.clusters()
        XCTAssertEqual(afterHide.flatMap { $0.entries }.count, 2,
                       "a filter flip invalidates the memo — the hidden Click's photo left the grouping")
        model.toggleHidden(clickB)
        XCTAssertEqual(model.clusters().flatMap { $0.entries }.count, 3,
                       "unhiding restores the full grouping — the memo keys on the id order, not staleness")
    }

    /// #608 — the per-section union rects the scroll-tick spine publish reads (instead of re-querying every
    /// item's attributes every frame) must equal the union of that section's laid-out cell frames, and be nil
    /// for an out-of-range or empty section.
    func test_sectionRects_matchTheUnionOfLaidOutCellFrames() {
        let layout = preparedLayout(rungPosition: 3.0, sectionCounts: [8, 21, 0, 2], feedZone: false)
        for (section, count) in [8, 21, 0, 2].enumerated() {
            var expected: CGRect?
            for item in 0..<count {
                guard let attrs = layout.layoutAttributesForItem(at: IndexPath(item: item, section: section))
                else { continue }
                expected = expected.map { $0.union(attrs.frame) } ?? attrs.frame
            }
            if let expected {
                XCTAssertEqual(layout.sectionRect(at: section), expected,
                               "section \(section)'s rect is the union of its cell frames")
            } else {
                XCTAssertNil(layout.sectionRect(at: section), "an empty section has no rect")
            }
        }
        XCTAssertNil(layout.sectionRect(at: 99), "out-of-range is nil, never a crash")
    }

    /// #608 — the union rects also hold in the Feed zone (one flat run) and refresh on re-prepare.
    func test_sectionRects_feedZoneAndReprepare() {
        let layout = preparedLayout(rungPosition: 0, sectionCounts: [3], feedZone: true)
        guard let rect = layout.sectionRect(at: 0) else { return XCTFail("feed section has a rect") }
        let first = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))!.frame
        let last = layout.layoutAttributesForItem(at: IndexPath(item: 2, section: 0))!.frame
        XCTAssertEqual(rect, first.union(last), "feed-zone rect spans first through last row")

        // Re-prepare at a different zoom — the rects must be rebuilt, not stale.
        layout.appliedIsFeedZone = false
        layout.rungPosition = 3.0
        layout.prepare()
        XCTAssertNotEqual(layout.sectionRect(at: 0), rect, "re-prepare rebuilds the union rects")
    }
}
