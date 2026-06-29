import CoreGraphics
import Foundation

// MARK: - StreamLayoutEstimate — the pure, unit-testable estimate of a feed block's rendered height (must-fix 3)
//
// The Timeline Spine weights each mark by its block's RENDERED height so the spine is a true 1:1 vertical map
// of the wrapped feed (ADR-0022 Item 8). The source of truth is the MEASURED height the block geometry
// reporter emits; this estimate is the first-frame fallback used until a block has measured (or for a bucket
// just scrolled into existence), so the spine is never wildly wrong before measurement lands.
//
// The estimate mirrors `ClusterBlock`'s layout exactly: an adaptive `LazyVGrid` of square `cell`-pt thumbs,
// `cellSpacing` apart, wrapping ~`columns` per row, above which sits a one-line header. A taller bucket is
// taller because it wraps into MORE ROWS — NOT linearly in photo count (the bug the must-fix corrects: 14
// photos at ~4 columns is 4 rows ≈ 3.5× a one-photo block, not 14×).
enum StreamLayoutEstimate {

    /// The `ClusterBlock` grid cell edge (points) — kept in lock-step with `ClusterBlock.cell`.
    static let cell: CGFloat = 76
    /// The `ClusterBlock` grid inter-cell spacing — kept in lock-step with `ClusterBlock.cellSpacing`.
    static let cellSpacing: CGFloat = 5
    /// The bucket header's rendered height (a ~10.5pt semibold line) plus the VStack spacing to the grid.
    static let headerHeight: CGFloat = 14
    static let headerToGridSpacing: CGFloat = 6
    /// The big-photo feed ROW height estimate (Feed level): a ~full-width 4:3 photo. Only the RELATIVE weight
    /// matters at the Feed level (every row is one member, so all weights are equal) — the absolute value is
    /// immaterial, but a sane default keeps the math non-degenerate before measurement.
    static let feedRowHeight: CGFloat = 320

    /// How many adaptive columns a `LazyVGrid(.adaptive(minimum: cell, maximum: cell), spacing: cellSpacing)`
    /// fits across `feedWidth`. SwiftUI fits `floor((width + spacing) / (cell + spacing))` columns, floored at
    /// 1. A non-positive width falls back to 1 column (degenerate, but never a divide-by-zero or 0 columns).
    static func columns(feedWidth: CGFloat) -> Int {
        guard feedWidth > 0 else { return 1 }
        let n = Int(((feedWidth + cellSpacing) / (cell + cellSpacing)).rounded(.down))
        return max(1, n)
    }

    /// Estimate one block's rendered height in points. A FEED-level block is one big photo row. A ZOOMED-OUT
    /// block is a header above a wrapped grid: `ceil(memberCount / columns)` rows of `cell`-tall thumbs,
    /// `cellSpacing` between rows. Mirrors `ClusterBlock` so the spine's pre-measurement fallback matches the
    /// rendered block closely (must-fix 3).
    static func blockHeight(memberCount: Int, feedWidth: CGFloat, isFeedLevel: Bool) -> CGFloat {
        if isFeedLevel { return feedRowHeight }
        let cols = columns(feedWidth: feedWidth)
        let count = max(1, memberCount)
        let rows = Int((Double(count) / Double(cols)).rounded(.up))
        let safeRows = max(1, rows)
        let gridHeight = CGFloat(safeRows) * cell + CGFloat(safeRows - 1) * cellSpacing
        return headerHeight + headerToGridSpacing + gridHeight
    }
}
