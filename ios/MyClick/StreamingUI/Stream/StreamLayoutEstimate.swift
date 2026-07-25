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
// coarsest — the small end of the size ramp), `cellSpacing` apart, wrapping ~`columns` per row. The continuous
// single-section grid draws NO per-bucket header (the header band was removed with the bucket sections), so the
// estimate is the wrapped GRID height alone. A taller bucket is taller because it wraps into MORE ROWS — NOT
// linearly in photo count (the bug the must-fix corrects: 14 photos at ~4 columns is 4 rows ≈ 3.5× a one-photo
// block, not 14×).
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

    /// The DEGENERATE size-ramp ceiling (points) — the anchor `cellSize` uses when a pure-geometry caller
    /// supplies no real `feedWidth` (the true ceiling is the feed width: 1-up). Historically the rung-1
    /// contact-sheet cell of the retired linear ramp; retained as the no-width anchor + a sane lower bound on
    /// the ceiling.
    static let cell: CGFloat = 76
    /// The MINIMUM grid cell edge (points) — the floor the zoom-shrink curve bottoms out on at the COARSEST
    /// reachable rung. No rung may produce a thumbnail smaller than this; it is also the de-facto zoom-out
    /// limit (the coarsest rung lands exactly here, so a further pinch-out can't shrink the cells past it).
    static let minCell: CGFloat = 48
    /// The `ClusterBlock` grid inter-cell spacing — kept in lock-step with `ClusterBlock.cellSpacing`.
    static let cellSpacing: CGFloat = 5

    /// The CONTINUOUS grid cell edge (points) for a continuous `rungPosition` (the Double position into
    /// `BucketLadder`, 0.0 at the Feed floor) — the single source of truth for how big a thumb is at the current
    /// pinch scale, read IDENTICALLY by the rendered grid and the spine's pre-measurement estimate
    /// (`columns` / `blockHeight`) so the spine marks and blocks stay 1:1 — desyncing them reintroduces the
    /// clip / mis-size bugs.
    ///
    /// THE SIZE RAMP — LOG-LINEAR (#606, Carl 2026-07-03: "make zooming feel linear"). ONE exponential curve
    /// across the whole ladder: `size(pos) = ceiling · (minCell/ceiling)^(pos/coarsest)`, where the ceiling is
    /// `feedWidth` (the 1-up photo) and the floor is `minCell` at the coarsest position. Equal pinch travel now
    /// gives an equal RELATIVE size change everywhere on the ramp — which is what "linear zoom feel" means to
    /// fingers (pinching 2× always grows/shrinks the photos by the same factor).
    ///
    /// WHY (the retired two-segment ramp was F10's residual stickiness): it was linear-in-pos with wildly
    /// different slopes — 76pt→48pt across ELEVEN rungs (columns barely move for most of the scale range: a
    /// 5→6-column change needed an impossible ~4.8× finger spread) and then 382pt→76pt inside ONE rung (the
    /// whole 1↔4-column experience crammed into a sliver: the 3-column stop was ~1.5mm of finger travel). The
    /// log-linear ramp spreads the column stops across the whole pinch range with widths that taper naturally
    /// (~1/k) toward higher counts.
    ///
    /// Anchors preserved: pos 0 ⇒ `feedWidth` (1-up), the coarsest position ⇒ exactly `minCell` (the zoom-out
    /// limit — the coarsest columns-across count is unchanged). Monotonically decreasing, no cliff. A caller
    /// with no real `feedWidth` (pure-geometry / legacy discrete paths) anchors the ceiling at `cell` instead —
    /// still log-linear, still floor-true.
    static func cellSize(forRungPosition pos: CGFloat, feedWidth: CGFloat = 0) -> CGFloat {
        let coarsest = max(1, CGFloat(BucketLadder.count - 1))
        let p = max(0, min(coarsest, pos))
        let ceiling = max(cell, feedWidth)      // no real width (<= `cell`, incl. 0) ⇒ the legacy `cell` anchor
        guard ceiling > minCell else { return minCell }
        let size = ceiling * pow(minCell / ceiling, p / coarsest)
        return max(minCell, min(ceiling, size))
    }

    /// The per-rung grid cell edge (points) — the DISCRETE wrapper over the continuous ramp, evaluated at the
    /// integer rung position (no-width anchor). Kept so the discrete callers + the spine-estimate tests still
    /// resolve; the coarsest rung still lands exactly on `minCell`.
    static func cellSize(forRung rung: Int) -> CGFloat {
        cellSize(forRungPosition: CGFloat(rung))
    }

    /// The INVERSE of `continuousColumns` (X59 snap-to-grid, Carl 2026-07-13): the continuous `rungPosition` whose
    /// flow-in layout lands EXACTLY `columns` whole thumbs across `feedWidth`. On pinch release the grid snaps to
    /// the nearest whole column count; this returns the scale-position to animate to. Derived by inverting the
    /// log-linear `cellSize` ramp: `continuousColumns == K` needs `cellSize == (feedWidth+spacing)/K - spacing`, and
    /// `cellSize(pos) = ceiling·(minCell/ceiling)^(pos/coarsest)` inverts to `pos = coarsest·ln(target/ceiling) /
    /// ln(minCell/ceiling)`. `columns == 1` yields `pos == 0` (the Feed floor / 1-up). Clamped to `[0, coarsest]`.
    static func rungPosition(forColumns columns: Int, feedWidth: CGFloat) -> CGFloat {
        let coarsest = max(1, CGFloat(BucketLadder.count - 1))
        let k = max(1, columns)
        let ceiling = max(cell, feedWidth)
        guard ceiling > minCell else { return 0 }
        let targetCell = max(minCell, min(ceiling, (feedWidth + cellSpacing) / CGFloat(k) - cellSpacing))
        let den = log(Double(minCell / ceiling))
        guard den != 0 else { return 0 }
        let pos = Double(coarsest) * (log(Double(targetCell / ceiling)) / den)
        return max(0, min(coarsest, CGFloat(pos)))
    }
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

    /// How many thumbs `StreamGridLayout.prepareFlowIn` actually puts on ONE ROW at `feedWidth` and a continuous
    /// `rungPosition` — the flow-in layout's OWN wrap rule, stated once here so the layout and every reader of the
    /// rows (the spine's marks, the ViewTime blocks) compute the identical partition and cannot drift.
    /// `prepareFlowIn` advances by `pitch = cellEdge + cellSpacing` per thumb and wraps as soon as the next thumb
    /// would start at or past `feedWidth - 0.5`, so a row holds the smallest `k` with `k * pitch >= feedWidth - 0.5`
    /// — i.e. `ceil((feedWidth - 0.5) / pitch)`, floored at 1.
    ///
    /// NOT `columns(...)`, and the difference is load-bearing (AF59). `columns` is `floor((feedWidth + cellSpacing)
    /// / pitch)` — how many thumbs fit WHOLLY inside the width — but flow-in deliberately lets the last thumb of a
    /// row overrun the edge and be clipped, so a row carries one MORE photo than `columns` reports across most of
    /// the pinch (at a continuous column count of 2.5: `columns` says 2, a row holds 3). The two agree only at a
    /// snapped whole-column rung. Anything that partitions the RENDERED ROWS must read this, not `columns`, or it
    /// silently stops matching the rows mid-pinch.
    static func itemsPerRow(feedWidth: CGFloat, rungPosition pos: CGFloat) -> Int {
        let cellEdge = max(1, cellSize(forRungPosition: pos, feedWidth: feedWidth))
        let k = ((feedWidth - 0.5) / (cellEdge + cellSpacing)).rounded(.up)
        guard k.isFinite, k > 1 else { return 1 }
        return Int(k)
    }

    /// The rendered height (points) of ONE flow-in row — the square thumb's edge. Every row is exactly this tall:
    /// `prepareFlowIn` lays hard-coded `cellEdge x cellEdge` frames off `(feedWidth, rungPosition)` alone, with no
    /// dependence on the photos in the row. So this is the spine's entire pre-measurement mark-height estimate now
    /// that a zoomed mark IS a row (AF59) — a row's member count cannot change its height, only its heat.
    static func rowHeight(feedWidth: CGFloat, rungPosition pos: CGFloat) -> CGFloat {
        max(1, cellSize(forRungPosition: pos, feedWidth: feedWidth))
    }

    /// Estimate one block's rendered height in points for a CONTINUOUS `rungPosition` (Item 3). A FEED-level
    /// block is one big photo row. A ZOOMED-OUT block is a wrapped grid — `ceil(memberCount / columns)` rows of
    /// continuously-scaled `cellSize`-tall thumbs, `cellSpacing` between rows, with NO header band (the
    /// continuous single-section grid draws no per-bucket header, so the estimate is the grid height alone;
    /// adding the retired 20pt header term over-estimated every mark and broke the layout⇄spine 1:1 invariant).
    /// Reads the SAME continuous `cellSize(forRungPosition:feedWidth:)` and `columns(feedWidth:rungPosition:)` the
    /// rendered `ClusterBlock` uses, so the spine's pre-measurement fallback matches the rendered block at every
    /// point on the pinch ramp (must-fix 3 — spine ⇄ block lock-step; desyncing them reintroduces the clip bugs).
    static func blockHeight(memberCount: Int, feedWidth: CGFloat, isFeedLevel: Bool,
                            rungPosition pos: CGFloat) -> CGFloat {
        if isFeedLevel { return feedRowHeight }
        let cellEdge = cellSize(forRungPosition: pos, feedWidth: feedWidth)
        let cols = columns(feedWidth: feedWidth, rungPosition: pos)
        let count = max(1, memberCount)
        let rows = Int((Double(count) / Double(cols)).rounded(.up))
        let safeRows = max(1, rows)
        let gridHeight = CGFloat(safeRows) * cellEdge + CGFloat(safeRows - 1) * cellSpacing
        return gridHeight
    }

    /// The DISCRETE block-height wrapper — evaluated at an integer rung position. Kept so the discrete callers +
    /// the spine-estimate tests still resolve; byte-identical to the old per-rung estimate at integer rungs.
    static func blockHeight(memberCount: Int, feedWidth: CGFloat, isFeedLevel: Bool, rung: Int) -> CGFloat {
        blockHeight(memberCount: memberCount, feedWidth: feedWidth, isFeedLevel: isFeedLevel,
                    rungPosition: CGFloat(rung))
    }
}
