import XCTest
import CoreGraphics
@testable import MyClick

/// Zoom-shrink — as the Stream zooms OUT (coarser rungs) the bucket-grid THUMBNAILS shrink so more photos fit
/// per page, down to a ~48pt floor that IS the zoom-out limit. These exercise the pure cell-per-rung curve in
/// `StreamLayoutEstimate` (no SwiftUI, no gesture, no clock) and prove the spine's height/column estimate reads
/// the SAME scaled cell as the rendered grid (so the spine marks and blocks stay 1:1).
final class StreamZoomShrinkTests: XCTestCase {

    // MARK: The cell-per-rung curve (finest ≈ 76, coarsest ≈ 48, monotonic, never < 48)

    func test_cellSize_finestNonFeedRungIsSeventySix() {
        // The finest GRID rung is 1 (rung 0 is Feed / big photos). The curve starts at the ~76pt contact-sheet
        // cell there — the upper bound, kept in `StreamLayoutEstimate.cell`.
        XCTAssertEqual(StreamLayoutEstimate.cellSize(forRung: 1), StreamLayoutEstimate.cell, accuracy: 1e-9,
                       "the finest non-Feed rung renders the full ~76pt cell")
        XCTAssertEqual(StreamLayoutEstimate.cell, 76, accuracy: 1e-9, "the finest cell is ~76pt")
    }

    func test_cellSize_coarsestReachableRungIsTheFloor() {
        // The coarsest reachable rung lands EXACTLY on the ~48pt floor — that floor IS the zoom-out limit, so a
        // further pinch-out can't shrink the cells past it.
        let coarsest = BucketLadder.count - 1
        XCTAssertEqual(StreamLayoutEstimate.cellSize(forRung: coarsest), StreamLayoutEstimate.minCell,
                       accuracy: 1e-9, "the coarsest reachable rung's cell is exactly the ~48pt floor")
        XCTAssertEqual(StreamLayoutEstimate.minCell, 48, accuracy: 1e-9, "the floor is ~48pt")
    }

    func test_cellSize_isMonotonicallyNonIncreasingAsRungCoarsens() {
        // Across every grid rung (1 → coarsest) the cell only ever SHRINKS or holds — never grows as you zoom
        // out. A strictly-decreasing curve in practice, but assert non-increasing to be robust to re-tuning.
        var last = StreamLayoutEstimate.cellSize(forRung: 1)
        for r in 2..<BucketLadder.count {
            let c = StreamLayoutEstimate.cellSize(forRung: r)
            XCTAssertLessThanOrEqual(c, last, "rung \(r)'s cell must not be larger than rung \(r-1)'s")
            last = c
        }
    }

    func test_cellSize_neverBelowTheFloor_atAnyRung() {
        // THE FLOOR INVARIANT: no rung — including out-of-range / over-coarse indices — may produce a cell below
        // ~48pt. This is the privacy-irrelevant but UX-critical clamp that makes the floor the zoom-out limit.
        for r in -3...(BucketLadder.count + 5) {
            XCTAssertGreaterThanOrEqual(StreamLayoutEstimate.cellSize(forRung: r), StreamLayoutEstimate.minCell,
                                        "rung \(r) produced a cell below the ~48pt floor")
        }
    }

    func test_cellSize_neverAboveTheCeiling_atAnyRung() {
        // Symmetric clamp: no rung exceeds the finest ~76pt cell (a coarser rung can't somehow render BIGGER
        // thumbs than the finest). Feed (rung 0) is immaterial here (big photos, not this grid) but still
        // clamps to the ceiling rather than overshooting.
        for r in -3...(BucketLadder.count + 5) {
            XCTAssertLessThanOrEqual(StreamLayoutEstimate.cellSize(forRung: r), StreamLayoutEstimate.cell,
                                     "rung \(r) produced a cell above the ~76pt ceiling")
        }
    }

    func test_cellSize_clampsOutOfRangeRungsToTheEnds() {
        // A rung below the finest grid rung clamps to the ~76pt ceiling; one past the coarsest clamps to the
        // ~48pt floor — the curve never extrapolates beyond its endpoints.
        XCTAssertEqual(StreamLayoutEstimate.cellSize(forRung: 0), StreamLayoutEstimate.cell, accuracy: 1e-9,
                       "Feed/finer-than-grid clamps to the ~76pt ceiling")
        XCTAssertEqual(StreamLayoutEstimate.cellSize(forRung: -10), StreamLayoutEstimate.cell, accuracy: 1e-9)
        XCTAssertEqual(StreamLayoutEstimate.cellSize(forRung: 9999), StreamLayoutEstimate.minCell, accuracy: 1e-9,
                       "coarser-than-coarsest clamps to the ~48pt floor")
    }

    func test_cellSize_interpolatesBetweenTheEnds() {
        // A mid-ladder rung sits strictly BETWEEN the floor and the ceiling — the curve genuinely interpolates,
        // it isn't a two-value step. (The exact midpoint depends on the ladder length; assert the open band.)
        let mid = (1 + (BucketLadder.count - 1)) / 2
        let c = StreamLayoutEstimate.cellSize(forRung: mid)
        XCTAssertGreaterThan(c, StreamLayoutEstimate.minCell, "a mid rung is above the floor")
        XCTAssertLessThan(c, StreamLayoutEstimate.cell, "a mid rung is below the ceiling")
    }

    // MARK: The estimate reads the SAME scaled cell as the rendered grid (spine ⇄ block lock-step)

    func test_columns_useTheScaledCell_moreColumnsWhenZoomedOut() {
        // As the cell shrinks at coarser rungs, MORE columns fit across the same width — the whole point of
        // zoom-shrink (more photos per page). `columns` must read the per-rung cell, not a fixed 76pt.
        let width: CGFloat = 327
        let fine = StreamLayoutEstimate.columns(feedWidth: width, rung: 1)                       // 76pt cells
        let coarse = StreamLayoutEstimate.columns(feedWidth: width, rung: BucketLadder.count - 1) // 48pt cells
        XCTAssertEqual(fine, 4, "327pt fits 4 × 76pt cells (finest rung)")
        XCTAssertGreaterThan(coarse, fine, "shrunk ~48pt cells fit MORE columns across the same width")
    }

    func test_columns_matchTheClusterBlockFormulaExactly() {
        // The estimate's column count must equal the rendered grid's own `floor((w+spacing)/(cell+spacing))`
        // computed off the SAME scaled cell — any drift desyncs the spine from the blocks (the clip bug).
        let width: CGFloat = 327
        for r in 1..<BucketLadder.count {
            let c = StreamLayoutEstimate.cellSize(forRung: r)
            let expected = max(1, Int(((width + StreamLayoutEstimate.cellSpacing) /
                                       (c + StreamLayoutEstimate.cellSpacing)).rounded(.down)))
            XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: width, rung: r), expected,
                           "rung \(r): the estimate's columns must match the grid's own formula on the scaled cell")
        }
    }

    func test_blockHeight_usesTheScaledCellRowHeight() {
        // The block-height estimate's GRID portion is `rows * cellEdge + (rows-1) * spacing` using the SAME
        // rung-scaled `cellSize` the rendered grid lays out. Reconstruct it independently and compare.
        let width: CGFloat = 327
        let count = 14
        for r in 1..<BucketLadder.count {
            let cellEdge = StreamLayoutEstimate.cellSize(forRung: r)
            let cols = StreamLayoutEstimate.columns(feedWidth: width, rung: r)
            let rows = Int((Double(count) / Double(cols)).rounded(.up))
            let safeRows = max(1, rows)
            let expectedGrid = CGFloat(safeRows) * cellEdge + CGFloat(safeRows - 1) * StreamLayoutEstimate.cellSpacing
            let expected = StreamLayoutEstimate.headerHeight + StreamLayoutEstimate.headerToGridSpacing + expectedGrid

            let actual = StreamLayoutEstimate.blockHeight(memberCount: count, feedWidth: width,
                                                          isFeedLevel: false, rung: r)
            XCTAssertEqual(actual, expected, accuracy: 1e-6,
                           "rung \(r): blockHeight must be built from the rung-scaled cell, exactly as the grid lays out")
        }
    }

    func test_blockHeight_feedLevelIgnoresRung() {
        // A Feed-level block is one big photo row regardless of rung — the scaled grid cell doesn't apply.
        for r in 0..<BucketLadder.count {
            XCTAssertEqual(StreamLayoutEstimate.blockHeight(memberCount: 1, feedWidth: 327, isFeedLevel: true, rung: r),
                           StreamLayoutEstimate.feedRowHeight, accuracy: 1e-9,
                           "Feed level is the big-photo row height at every rung")
        }
    }

    func test_blockHeight_sameBucketIsShorterWhenZoomedOut() {
        // End-to-end: the SAME bucket of photos estimates SHORTER at a coarser rung than a finer one — smaller
        // cells AND more columns both reduce the wrapped height, so more of the feed fits per page.
        let width: CGFloat = 327
        let count = 24
        let fine = StreamLayoutEstimate.blockHeight(memberCount: count, feedWidth: width, isFeedLevel: false, rung: 1)
        let coarse = StreamLayoutEstimate.blockHeight(memberCount: count, feedWidth: width, isFeedLevel: false,
                                                      rung: BucketLadder.count - 1)
        XCTAssertLessThan(coarse, fine, "the same bucket wraps shorter at a coarser rung (smaller cells, more columns)")
    }
}
