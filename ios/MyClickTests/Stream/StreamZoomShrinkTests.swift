import XCTest
import CoreGraphics
@testable import MyClick

/// Zoom-shrink — as the Stream zooms OUT (coarser rungs) the bucket-grid THUMBNAILS shrink so more photos fit
/// per page, down to a ~48pt floor that IS the zoom-out limit. These exercise the pure cell-per-rung curve in
/// `StreamLayoutEstimate` (no SwiftUI, no gesture, no clock) and prove the spine's height/column estimate reads
/// the SAME scaled cell as the rendered grid (so the spine marks and blocks stay 1:1).
final class StreamZoomShrinkTests: XCTestCase {

    // MARK: The cell-per-rung curve (finest ≈ 76, coarsest ≈ 48, monotonic, never < 48)

    func test_cellSize_isLogLinear_equalRatioPerRung() {
        // THE LINEAR-FEEL CONTRACT (#606): the size ramp is LOG-LINEAR — every rung shrinks the cell by the SAME
        // RATIO, so equal pinch travel gives an equal relative size change anywhere on the ramp. Anchors: pos 0
        // is the full feed width (1-up) and the coarsest position is exactly the ~48pt floor.
        let feedWidth: CGFloat = 382
        let coarsest = BucketLadder.count - 1
        XCTAssertEqual(StreamLayoutEstimate.cellSize(forRungPosition: 0, feedWidth: feedWidth), feedWidth,
                       accuracy: 1e-6, "pos 0 anchors at feed-width 1-up")
        XCTAssertEqual(StreamLayoutEstimate.cellSize(forRungPosition: CGFloat(coarsest), feedWidth: feedWidth),
                       StreamLayoutEstimate.minCell, accuracy: 1e-6, "the coarsest position anchors at the floor")
        let firstRatio = StreamLayoutEstimate.cellSize(forRungPosition: 1, feedWidth: feedWidth)
            / StreamLayoutEstimate.cellSize(forRungPosition: 0, feedWidth: feedWidth)
        for r in 1..<coarsest {
            let ratio = StreamLayoutEstimate.cellSize(forRungPosition: CGFloat(r + 1), feedWidth: feedWidth)
                / StreamLayoutEstimate.cellSize(forRungPosition: CGFloat(r), feedWidth: feedWidth)
            XCTAssertEqual(ratio, firstRatio, accuracy: 1e-9,
                           "rung \(r)->\(r + 1) shrinks by the same ratio as every other rung — log-linear")
        }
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
        // zoom-shrink. Under the log-linear ramp (#606) the fine rungs are near-1-up big photos and the column
        // count climbs across the WHOLE ladder toward the ~48pt-floor coarse end.
        let width: CGFloat = 327
        let fine = StreamLayoutEstimate.columns(feedWidth: width, rung: 1)                        // near-1-up
        let coarse = StreamLayoutEstimate.columns(feedWidth: width, rung: BucketLadder.count - 1) // 48pt cells
        XCTAssertEqual(fine, 1, "rung 1 on the log-linear ramp is near-1-up big photos")
        XCTAssertEqual(coarse, 6, "327pt fits 6 × ~48pt floor cells at the coarsest rung")
        XCTAssertGreaterThan(coarse, fine, "shrunk cells fit MORE columns across the same width")
    }

    func test_columns_matchTheClusterBlockFormulaExactly() {
        // The estimate's column count must equal the rendered grid's own `floor((w+spacing)/(cell+spacing))`
        // computed off the SAME (width-aware) scaled cell — any drift desyncs the spine from the blocks (the
        // clip bug). The cell is width-aware across the whole log-linear ramp, so the expectation must be too.
        let width: CGFloat = 327
        for r in 1..<BucketLadder.count {
            let c = StreamLayoutEstimate.cellSize(forRungPosition: CGFloat(r), feedWidth: width)
            let expected = max(1, Int(((width + StreamLayoutEstimate.cellSpacing) /
                                       (c + StreamLayoutEstimate.cellSpacing)).rounded(.down)))
            XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: width, rung: r), expected,
                           "rung \(r): the estimate's columns must match the grid's own formula on the scaled cell")
        }
    }

    func test_blockHeight_usesTheScaledCellRowHeight() {
        // The block-height estimate's GRID portion is `rows * cellEdge + (rows-1) * spacing` using the SAME
        // (width-aware) scaled `cellSize` the rendered grid lays out. Reconstruct independently and compare.
        let width: CGFloat = 327
        let count = 14
        for r in 1..<BucketLadder.count {
            let cellEdge = StreamLayoutEstimate.cellSize(forRungPosition: CGFloat(r), feedWidth: width)
            let cols = StreamLayoutEstimate.columns(feedWidth: width, rung: r)
            let rows = Int((Double(count) / Double(cols)).rounded(.up))
            let safeRows = max(1, rows)
            let expectedGrid = CGFloat(safeRows) * cellEdge + CGFloat(safeRows - 1) * StreamLayoutEstimate.cellSpacing
            // Header-free: the continuous single-section grid draws no per-bucket header, so `blockHeight` is the
            // wrapped GRID height alone (the retired 20pt header term over-estimated every mark by ~20pt).
            let expected = expectedGrid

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

    // MARK: The CONTINUOUS single-axis ramp (Item 3 — Feed = 1-up, no per-rung cliff)

    func test_continuousCell_matchesTheDiscreteWrapperAtIntegerPositions() {
        // The discrete `cellSize(forRung:)` is just the continuous curve at an integer position — so the
        // integer-rung endpoints (76 / 48) and every grid rung between stay byte-identical. Proves the discrete
        // callers/tests are unaffected by the continuous rewrite.
        for r in 0..<BucketLadder.count {
            XCTAssertEqual(StreamLayoutEstimate.cellSize(forRungPosition: CGFloat(r)),
                           StreamLayoutEstimate.cellSize(forRung: r), accuracy: 1e-9,
                           "the continuous curve at integer position \(r) equals the discrete per-rung cell")
        }
    }

    func test_continuousCell_growsSmoothlyTowardFeedWidthAsPositionApproachesTheFeedFloor() {
        // THE FEED APPROACH: as the position falls to the Feed floor (0) the cell grows continuously toward
        // exactly `feedWidth` (one photo per column = Feed) — the 1-up view IS the ramp's bottom, not a mode
        // behind a cliff. Strict betweenness at a mid position proves genuine interpolation.
        let feedWidth: CGFloat = 327
        let atFloor = StreamLayoutEstimate.cellSize(forRungPosition: 0, feedWidth: feedWidth)
        let further = StreamLayoutEstimate.cellSize(forRungPosition: 1, feedWidth: feedWidth)
        let mid = StreamLayoutEstimate.cellSize(forRungPosition: 0.5, feedWidth: feedWidth)
        XCTAssertEqual(atFloor, feedWidth, accuracy: 1e-6, "pos 0 = feed-width 1-up (the Feed view IS the ramp's bottom)")
        XCTAssertGreaterThan(mid, further, "a finer position grows the cell")
        XCTAssertLessThan(mid, atFloor, "but stays BELOW feed-width until the floor — a smooth ramp, no cliff")
    }

    func test_continuousCell_isMonotonicAcrossTheWholeRamp_noCliff() {
        // Walk the ENTIRE continuous position range (Feed floor 0 → coarsest) in fine steps: the cell only ever
        // shrinks (or holds) as the position coarsens — never a jump UP, never a discontinuity. This is the
        // single-axis "no cliff" guarantee the size ramp must hold across the whole pinch, not just at rungs.
        let feedWidth: CGFloat = 327
        let coarsest = CGFloat(BucketLadder.count - 1)
        var last = StreamLayoutEstimate.cellSize(forRungPosition: 0, feedWidth: feedWidth)
        var pos: CGFloat = 0.02
        while pos <= coarsest {
            let c = StreamLayoutEstimate.cellSize(forRungPosition: pos, feedWidth: feedWidth)
            XCTAssertLessThanOrEqual(c, last + 1e-6, "position \(pos): the continuous cell jumped UP — a cliff")
            last = c
            pos += 0.02
        }
    }

    func test_continuousColumns_climbToOneUpAtTheFeedFloor_andGrowAsPhotosShrink() {
        // Columns ride the SAME continuous cell: at the Feed floor (pos 0) the cell is feed-width ⇒ exactly ONE
        // column (1-up = Feed); mid-ladder a few fit; at the coarse end several. So the column count climbs
        // smoothly 1 → 2 → 3 → … across the WHOLE pinch (#606), with 1-up the natural bottom.
        let width: CGFloat = 327
        let atFloor = StreamLayoutEstimate.columns(feedWidth: width, rungPosition: 0)
        let mid = StreamLayoutEstimate.columns(feedWidth: width, rungPosition: 8)
        let coarse = StreamLayoutEstimate.columns(feedWidth: width, rungPosition: CGFloat(BucketLadder.count - 1))
        XCTAssertEqual(atFloor, 1, "the Feed floor is exactly 1-up (one photo fills the column)")
        XCTAssertGreaterThan(mid, atFloor, "a mid-ladder position fits several columns")
        XCTAssertGreaterThan(coarse, mid, "the shrunk coarse-end cells fit even more columns")
    }

    func test_continuousColumns_neverDecreaseAsPositionCoarsens() {
        // The column count is monotonically NON-DECREASING from the Feed floor outward — a coarsening pinch can
        // only add columns (smaller photos), never drop one. The integer steps are the only "jumps", and they
        // are the natural contact-sheet reflow, not a size cliff (the cell underneath moves continuously).
        let width: CGFloat = 327
        let coarsest = CGFloat(BucketLadder.count - 1)
        var last = StreamLayoutEstimate.columns(feedWidth: width, rungPosition: 0)
        var pos: CGFloat = 0.05
        while pos <= coarsest {
            let n = StreamLayoutEstimate.columns(feedWidth: width, rungPosition: pos)
            XCTAssertGreaterThanOrEqual(n, last, "position \(pos): columns decreased while coarsening")
            last = n
            pos += 0.05
        }
    }

    func test_zoomInFromFourColumnsAdvancesThroughThreeTwoAndOneUp() {
        // Target F10: a zoom-IN spread from a 4-column contact sheet must keep moving toward 1-up. Band
        // positions are the LOG-LINEAR ramp's (#606) at width 370: 2 cols ≈ pos 4.15–6.62, 3 cols ≈ 6.62–8.39,
        // 4 cols ≈ 8.39–9.78.
        let width: CGFloat = 370   // iPhone-ish content width after StreamView gutters on a 390pt-wide device.

        XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: width, rungPosition: 9.0), 4,
                       "precondition: start in the 4-column band")
        XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: width, rungPosition: 7.5), 3,
                       "a continued zoom-in spread advances to 3 columns")
        XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: width, rungPosition: 5.3), 2,
                       "the same path continues into the 2-column masonry band")
        XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: width, rungPosition: 0.00), 1,
                       "the floor is true one-up, not a snap back to the previous multi-column rung")
    }
}
