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
// rung-scaled `cellSize(forRung:)` (~76pt at the finest non-Feed rung, shrinking toward ~48pt at the coarsest
// — the zoom-shrink feature), `cellSpacing` apart, wrapping ~`columns` per row, above which sits a one-line
// header. A taller bucket is taller because it wraps into MORE ROWS — NOT linearly in photo count (the bug the
// must-fix corrects: 14 photos at ~4 columns is 4 rows ≈ 3.5× a one-photo block, not 14×). As you zoom OUT the
// cell shrinks so more thumbs fit per page; the estimate reads the SAME per-rung cell as the rendered grid so
// the spine marks and blocks never desync (which reintroduces the clip / mis-size bugs).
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

    /// The per-rung grid cell edge (points) — the zoom-shrink curve. The single source of truth for how big a
    /// `ClusterBlock` thumb is at a given visible rung, read IDENTICALLY by the rendered grid (`ClusterBlock`)
    /// and the spine's pre-measurement estimate (`columns` / `blockHeight`) so the spine marks and blocks stay
    /// 1:1 — desyncing them reintroduces the clip / mis-size bugs.
    ///
    /// CURVE: a LINEAR interpolation from `cell` (~76pt) at the finest non-Feed rung (rung 1) DOWN to `minCell`
    /// (~48pt) at the coarsest rung (`BucketLadder.count - 1`). Because the coarsest reachable rung lands
    /// EXACTLY on `minCell` by construction, the floor IS the zoom-out limit — no rung yields a cell below it.
    /// Monotonically non-increasing in the rung index. Feed (rung 0) renders big photos, not this grid, so the
    /// value there is immaterial; we return `cell` for it. Clamped to `[minCell, cell]` defensively so the
    /// floor holds even if the ladder is re-tuned.
    static func cellSize(forRung rung: Int) -> CGFloat {
        // The finest grid rung is 1 (rung 0 is Feed / big photos); the coarsest is the last ladder index.
        let finest = 1
        let coarsest = max(finest, BucketLadder.count - 1)
        let r = max(finest, min(coarsest, rung))
        let span = CGFloat(coarsest - finest)
        guard span > 0 else { return cell }                 // single grid rung ⇒ no interpolation
        let t = CGFloat(r - finest) / span                  // 0 at finest, 1 at coarsest
        let size = cell - (cell - minCell) * t
        return max(minCell, min(cell, size))
    }
    /// The bucket header's rendered height (a ~10.5pt semibold line) plus the VStack spacing to the grid.
    static let headerHeight: CGFloat = 14
    static let headerToGridSpacing: CGFloat = 6
    /// The big-photo feed ROW height estimate (Feed level): a ~full-width 4:3 photo. Only the RELATIVE weight
    /// matters at the Feed level (every row is one member, so all weights are equal) — the absolute value is
    /// immaterial, but a sane default keeps the math non-degenerate before measurement.
    static let feedRowHeight: CGFloat = 320

    /// How many columns the EAGER grid fits across `feedWidth` AT A GIVEN RUNG. SwiftUI / `ClusterBlock` fit
    /// `floor((width + spacing) / (cell + spacing))` columns, floored at 1, where `cell` is the rung-scaled
    /// size — so as the cell shrinks at coarser rungs MORE columns fit per row (the point of zoom-shrink). A
    /// non-positive width falls back to 1 column (degenerate, but never a divide-by-zero or 0 columns).
    static func columns(feedWidth: CGFloat, rung: Int) -> Int {
        guard feedWidth > 0 else { return 1 }
        let c = cellSize(forRung: rung)
        let n = Int(((feedWidth + cellSpacing) / (c + cellSpacing)).rounded(.down))
        return max(1, n)
    }

    /// Estimate one block's rendered height in points AT A GIVEN RUNG. A FEED-level block is one big photo row.
    /// A ZOOMED-OUT block is a header above a wrapped grid: `ceil(memberCount / columns)` rows of rung-scaled
    /// `cellSize`-tall thumbs, `cellSpacing` between rows. Reads the SAME `cellSize(forRung:)` and `columns`
    /// the rendered `ClusterBlock` uses, so the spine's pre-measurement fallback matches the rendered block at
    /// every zoom level (must-fix 3 — spine ⇄ block lock-step; desyncing them reintroduces the clip bugs).
    static func blockHeight(memberCount: Int, feedWidth: CGFloat, isFeedLevel: Bool, rung: Int) -> CGFloat {
        if isFeedLevel { return feedRowHeight }
        let cellEdge = cellSize(forRung: rung)
        let cols = columns(feedWidth: feedWidth, rung: rung)
        let count = max(1, memberCount)
        let rows = Int((Double(count) / Double(cols)).rounded(.up))
        let safeRows = max(1, rows)
        let gridHeight = CGFloat(safeRows) * cellEdge + CGFloat(safeRows - 1) * cellSpacing
        return headerHeight + headerToGridSpacing + gridHeight
    }
}
