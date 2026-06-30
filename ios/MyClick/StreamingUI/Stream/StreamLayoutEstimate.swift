import CoreGraphics
import Foundation

// MARK: - StreamLayoutEstimate — the pure, unit-testable estimate of a feed block's rendered height (must-fix 3)
//
// The Timeline Spine weights each mark by its block's RENDERED height so the spine is a true 1:1 vertical map
// of the wrapped feed (ADR-0022 Item 8). The source of truth is the MEASURED height the block geometry
// reporter emits; this estimate is the first-frame fallback used until a block has measured (or for a bucket
// just scrolled into existence), so the spine is never wildly wrong before measurement lands.
//
// The estimate mirrors `ClusterBlock`'s layout exactly: an eager grid of square thumbs whose edge is the
// scale-driven `cellSize(forRungPosition:)` (~76pt at the finest grid position, shrinking toward ~48pt at the
// coarsest — the small end of the size ramp), `cellSpacing` apart, wrapping ~`columns` per row, above which
// sits a one-line header. A taller bucket is taller because it wraps into MORE ROWS — NOT linearly in photo
// count (the bug the must-fix corrects: 14 photos at ~4 columns is 4 rows ≈ 3.5× a one-photo block, not 14×).
// As you zoom OUT the cell shrinks so more thumbs fit per page; the estimate reads the SAME cell as the
// rendered grid so the spine marks and blocks never desync (which reintroduces the clip / mis-size bugs).
//
// SINGLE CONTINUOUS RAMP (Item 3 — Feed = 1-up): the cell edge is now a CONTINUOUS function of the pinch's
// `rungPosition` (the Double position into `BucketLadder`, 0.0 at the Feed floor), NOT the discrete rung. So a
// pinch grows / shrinks the photos smoothly the whole gesture instead of jumping a fixed size at each rung
// crossing. The ramp runs continuously from the ~48pt floor (coarsest), up through ~76pt (the finest grid
// position, rung 1), and on UP toward ~feed-width as the position falls below 1 toward the Feed floor — so
// 1-up (one photo per column) is simply the natural bottom of the size ramp, not a separate mode reached over
// a cliff. `columns(feedWidth:rungPosition:)` and `blockHeight(...rungPosition:)` read that SAME continuous
// cell, so the column count climbs smoothly toward 1 (Feed) and falls toward many as the photos shrink, with
// the spine estimate and the rendered grid agreeing 1:1 at EVERY point on the ramp (not just at the rungs).
// The discrete `cellSize(forRung:)` / `columns(feedWidth:rung:)` / `blockHeight(...rung:)` survive as thin
// wrappers (the continuous function at an integer position) so the integer-rung endpoints (76 / 48) are
// byte-identical and the discrete callers / tests still resolve.
enum StreamLayoutEstimate {

    /// The `ClusterBlock` grid cell edge (points) at the FINEST non-Feed rung — kept in lock-step with
    /// `ClusterBlock`'s scaled cell. As you zoom OUT (coarser rungs) the cell SHRINKS toward `minCell` so more
    /// thumbs fit per page (the zoom-shrink feature); `cellSize(forRung:)` is the single source of truth for
    /// the per-rung size. This `cell` is the rung-1 (finest non-Feed) value and the upper bound of that curve.
    static let cell: CGFloat = 76
    /// The MINIMUM grid cell edge (points) — the floor the zoom-shrink curve bottoms out on at the COARSEST
    /// reachable rung. No rung may produce a thumbnail smaller than this; it is also the de-facto zoom-out
    /// limit (the coarsest rung lands exactly here, so a further pinch-out can't shrink the cells past it).
    static let minCell: CGFloat = 48
    /// The `ClusterBlock` grid inter-cell spacing — kept in lock-step with `ClusterBlock.cellSpacing`.
    static let cellSpacing: CGFloat = 5

    /// The CONTINUOUS grid cell edge (points) for a continuous `rungPosition` (the Double position into
    /// `BucketLadder`, 0.0 at the Feed floor) — the single source of truth for how big a `ClusterBlock` thumb is
    /// at the current pinch scale, read IDENTICALLY by the rendered grid (`ClusterBlock`) and the spine's
    /// pre-measurement estimate (`columns` / `blockHeight`) so the spine marks and blocks stay 1:1 — desyncing
    /// them reintroduces the clip / mis-size bugs.
    ///
    /// THE SIZE RAMP (Item 3): one continuous curve over the whole pinch, no per-rung cliff. Two segments meet
    /// smoothly at the finest grid position (pos == 1, the ~76pt contact-sheet cell):
    ///   - pos >= 1 (the GRID zone): LINEAR from `cell` (~76pt) at pos 1 DOWN to `minCell` (~48pt) at the
    ///     coarsest position (`BucketLadder.count - 1`). The coarsest reachable position lands EXACTLY on
    ///     `minCell`, so the floor IS the zoom-out limit — no position yields a cell below it. Identical to the
    ///     old per-rung curve at integer positions.
    ///   - pos in [0, 1) (the FEED APPROACH): the cell GROWS from `cell` (~76pt at pos 1) UP toward `feedWidth`
    ///     (one photo filling the column = 1-up) as pos → 0. So the ramp continues smoothly PAST the finest
    ///     grid cell up to feed-width 1-up — that bottom of the ramp simply IS the Feed view. Linear in pos so
    ///     the photos grow steadily as you keep spreading toward Feed; clamped so it never exceeds `feedWidth`.
    /// Monotonically non-increasing as the position coarsens. `feedWidth <= 0` (degenerate) falls back to the
    /// grid-zone curve. Clamped to `[minCell, max(cell, feedWidth)]` defensively so the floor + the 1-up ceiling
    /// hold even if the ladder is re-tuned.
    static func cellSize(forRungPosition pos: CGFloat, feedWidth: CGFloat = 0) -> CGFloat {
        // The finest GRID position is 1 (position 0 is the Feed floor / 1-up); the coarsest is the last index.
        let finest: CGFloat = 1
        let coarsest = max(finest, CGFloat(BucketLadder.count - 1))
        if pos < finest {
            // FEED-APPROACH segment (pos in [0,1)): grow from the ~76pt finest grid cell up toward feed-width as
            // the position falls toward the Feed floor. Needs a real `feedWidth` ceiling; without one (a pure
            // geometry caller that didn't supply a width) hold at the finest grid cell so we never under/over-shoot.
            guard feedWidth > cell else { return cell }
            let p = max(0, pos)                              // 0 at the Feed floor, 1 at the finest grid cell
            let size = feedWidth - (feedWidth - cell) * p    // feedWidth at p=0 (1-up) → cell at p=1
            return max(cell, min(feedWidth, size))
        }
        // GRID segment (pos >= 1): the ~76pt → ~48pt shrink as the position coarsens.
        let p = min(coarsest, pos)
        let span = coarsest - finest
        guard span > 0 else { return cell }                 // single grid position ⇒ no interpolation
        let t = (p - finest) / span                         // 0 at finest, 1 at coarsest
        let size = cell - (cell - minCell) * t
        return max(minCell, min(cell, size))
    }

    /// The per-rung grid cell edge (points) — the DISCRETE wrapper over the continuous ramp, evaluated at the
    /// integer rung position. Kept so the discrete callers + the spine-estimate tests still resolve and the
    /// integer-rung endpoints (76pt at rung 1, 48pt at the coarsest) stay byte-identical. Feed (rung 0) renders
    /// big photos, not this grid, so the value there is immaterial; the curve returns `cell` for it.
    static func cellSize(forRung rung: Int) -> CGFloat {
        cellSize(forRungPosition: CGFloat(rung))
    }
    /// The bucket header's rendered height (a ~10.5pt semibold line) plus the VStack spacing to the grid.
    static let headerHeight: CGFloat = 14
    static let headerToGridSpacing: CGFloat = 6
    /// The big-photo feed ROW height estimate (Feed level): a ~full-width 4:3 photo. Only the RELATIVE weight
    /// matters at the Feed level (every row is one member, so all weights are equal) — the absolute value is
    /// immaterial, but a sane default keeps the math non-degenerate before measurement.
    static let feedRowHeight: CGFloat = 320

    /// How many columns the EAGER grid fits across `feedWidth` for a CONTINUOUS `rungPosition` (Item 3 — the
    /// single size axis). SwiftUI / `ClusterBlock` fit `floor((width + spacing) / (cell + spacing))` columns,
    /// floored at 1, where `cell` is the CONTINUOUS `cellSize(forRungPosition:feedWidth:)` — so as the photos
    /// shrink smoothly toward the coarse end MORE columns fit per row, and as they grow toward 1-up FEWER do,
    /// with no per-rung cliff. `feedWidth` is also the 1-up ceiling the cell grows to as the position nears the
    /// Feed floor (so at the very bottom the column count is exactly 1 = Feed). A non-positive width falls back
    /// to 1 column (degenerate, but never a divide-by-zero or 0 columns).
    static func columns(feedWidth: CGFloat, rungPosition pos: CGFloat) -> Int {
        // The integer column count is the FLOOR of the continuous column count (below) — kept defined as that
        // floor so the spine + every other reader of `columns(...)` stays byte-identical 1:1 with the
        // un-floored value the interpolated square layout rides.
        max(1, Int(continuousColumns(feedWidth: feedWidth, rungPosition: pos).rounded(.down)))
    }

    /// The UN-FLOORED column count — the smooth fractional number of columns the eager grid WOULD fit across
    /// `feedWidth` at a continuous `rungPosition`, before the floor that the integer `columns(...)` applies. This
    /// drives the square grid zone's column-count selection (the build-1060+ smoothness fix): the >=3-column
    /// justified layout packs `round(continuousColumns)` columns, so the column count flips at the perceptually-best
    /// MIDPOINT (`c = K.5`, natural hysteresis) instead of at the hard floor the shipped grid used — and the
    /// fractional value also keeps the spine's per-mark height estimate and the focal-anchor target continuous as
    /// the count approaches a boundary.
    ///
    /// IDENTICAL DENOMINATOR TO `columns(...)`: `(feedWidth + cellSpacing) / (cellSize(forRungPosition:feedWidth:)
    /// + cellSpacing)`, so `columns(...) == floor(continuousColumns(...))` exactly (the integer version is defined
    /// as that floor — the spine + every other reader of `columns(...)` is byte-identical to before). Clamped
    /// `>= 1.0` so the Feed-floor / degenerate end is never below one column. A non-positive `feedWidth`
    /// (pre-layout) returns `1.0` (one column, never a divide-by-zero).
    static func continuousColumns(feedWidth: CGFloat, rungPosition pos: CGFloat) -> Double {
        guard feedWidth > 0 else { return 1.0 }
        let c = cellSize(forRungPosition: pos, feedWidth: feedWidth)
        let raw = Double((feedWidth + cellSpacing) / (c + cellSpacing))
        return max(1.0, raw)
    }

    /// The DISCRETE column wrapper — evaluated at an integer rung position. Kept so the discrete callers + the
    /// column tests still resolve; byte-identical to the old per-rung column count at integer rungs (where the
    /// continuous cell equals the per-rung cell). No `feedWidth` ceiling is supplied, so a finer-than-grid
    /// position holds at the ~76pt cell — the grid call sites always pass a real rung >= 1.
    static func columns(feedWidth: CGFloat, rung: Int) -> Int {
        columns(feedWidth: feedWidth, rungPosition: CGFloat(rung))
    }

    /// Estimate one block's rendered height in points for a CONTINUOUS `rungPosition` (Item 3). A FEED-level
    /// block is one big photo row. A ZOOMED-OUT block is a header above a wrapped grid: `ceil(memberCount /
    /// columns)` rows of continuously-scaled `cellSize`-tall thumbs, `cellSpacing` between rows. Reads the SAME
    /// continuous `cellSize(forRungPosition:feedWidth:)` and `columns(feedWidth:rungPosition:)` the rendered
    /// `ClusterBlock` uses, so the spine's pre-measurement fallback matches the rendered block at every point on
    /// the pinch ramp (must-fix 3 — spine ⇄ block lock-step; desyncing them reintroduces the clip bugs).
    static func blockHeight(memberCount: Int, feedWidth: CGFloat, isFeedLevel: Bool,
                            rungPosition pos: CGFloat) -> CGFloat {
        if isFeedLevel { return feedRowHeight }
        let cellEdge = cellSize(forRungPosition: pos, feedWidth: feedWidth)
        let cols = columns(feedWidth: feedWidth, rungPosition: pos)
        let count = max(1, memberCount)
        let rows = Int((Double(count) / Double(cols)).rounded(.up))
        let safeRows = max(1, rows)
        let gridHeight = CGFloat(safeRows) * cellEdge + CGFloat(safeRows - 1) * cellSpacing
        return headerHeight + headerToGridSpacing + gridHeight
    }

    /// The DISCRETE block-height wrapper — evaluated at an integer rung position. Kept so the discrete callers +
    /// the spine-estimate tests still resolve; byte-identical to the old per-rung estimate at integer rungs.
    static func blockHeight(memberCount: Int, feedWidth: CGFloat, isFeedLevel: Bool, rung: Int) -> CGFloat {
        blockHeight(memberCount: memberCount, feedWidth: feedWidth, isFeedLevel: isFeedLevel,
                    rungPosition: CGFloat(rung))
    }

    /// ZONE-AWARE block-height estimate (CROP-RELAX (b) — the masonry fix). The plain `blockHeight(...)` above
    /// assumes a SQUARE grid: `ceil(count / cols)` rows of `cellSize`-tall thumbs. That is correct for the
    /// >=3-column square zone, but in the <=2-column MASONRY zone the rendered cells are `colWidth` wide (much
    /// wider than the square `cellSize`) and as tall as `colWidth / aspect` — so a masonry section is MUCH TALLER
    /// than the square estimate, and a spine fed the square estimate maps the masonry zone badly (the deferred
    /// note). This routes the estimate by the SAME column count the layout uses
    /// (`columns(feedWidth:rungPosition:) <= 2` ⇒ masonry) so the spine's pre-measurement fallback tracks the
    /// rendered masonry block, not a square grid.
    ///
    /// MASONRY ESTIMATE: with `cols` columns of width `colWidth = (feedWidth - (cols-1)*spacing) / cols`, the
    /// cells distribute across the columns shortest-first, so the TALLEST column (the section's height) is
    /// ~`ceil(count / cols)` cells tall. Each cell's height is `colWidth / aspect`; with the aspect unknown
    /// pre-decrypt the layout falls back to a 1:1 SQUARE (`colWidth` tall) — the same fallback this estimate uses,
    /// so the estimate matches the rendered first frame exactly. Once cells measure, the MEASURED height supersedes
    /// this anyway (`StreamViewModel.spineMarkWeights` prefers `blockHeights`); this is purely the first-frame /
    /// off-screen-section fallback.
    static func zonedBlockHeight(memberCount: Int, feedWidth: CGFloat, isFeedLevel: Bool,
                                 rungPosition pos: CGFloat) -> CGFloat {
        if isFeedLevel { return feedRowHeight }
        let cols = columns(feedWidth: feedWidth, rungPosition: pos)
        guard cols <= 2, feedWidth > 0 else {
            // >=3 columns (or a degenerate width): the square-grid estimate is correct — defer to it unchanged.
            return blockHeight(memberCount: memberCount, feedWidth: feedWidth, isFeedLevel: isFeedLevel,
                               rungPosition: pos)
        }
        // <=2 columns — the MASONRY estimate. Column width mirrors `prepareMasonryGridZone` exactly.
        let safeCols = max(1, cols)
        let colWidth = (feedWidth - CGFloat(safeCols - 1) * cellSpacing) / CGFloat(safeCols)
        let count = max(1, memberCount)
        let rows = Int((Double(count) / Double(safeCols)).rounded(.up))
        let safeRows = max(1, rows)
        // Each masonry cell falls back to a 1:1 square of `colWidth` (unknown aspect), so the tallest column is
        // `safeRows` cells of `colWidth` with `cellSpacing` between them — plus the header band (same as square).
        let gridHeight = CGFloat(safeRows) * colWidth + CGFloat(safeRows - 1) * cellSpacing
        return headerHeight + headerToGridSpacing + gridHeight
    }
}
