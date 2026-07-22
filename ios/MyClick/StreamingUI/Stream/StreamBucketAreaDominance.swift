import CoreGraphics
import Foundation

// MARK: - StreamBucketAreaDominance — which day-period bucket owns the viewport (pure)
//
// The Stream grid spotlights ONE day-period bucket at a time (Morning / Afternoon / Evening — see
// `StreamDayPeriodBucket` + `StreamGroupSpotlight`). AN-T5 / OCD48: the active bucket is the one with the MOST
// VISIBLE PIXEL AREA in the viewport — not the bucket owning the top-most (or last) visible cell. A straddle
// where the previous bucket still peeks at the top while the next already fills most of the screen must light
// the dominant bucket.
//
// HYSTERESIS. Ties and near-ties must not flicker. Keep the current bucket until a challenger clearly leads by
// either ~10% of the total visible photo area OR by at least one full row's worth of viewport area (whichever
// threshold is larger). Carl accepted edge cases: straddle → new wins when it dominates; tiny/huge buckets
// natural; top/bottom of feed OK.
//
// Pure value logic — no UIKit, no view, no store. Callers supply already-aggregated per-bucket areas (same
// units — typically viewport-area shares from `ViewTimeAreaShare`) and the sticky current index.

enum StreamBucketAreaDominance {

    /// Challenger must lead the current bucket by this fraction of the TOTAL visible photo area before a switch.
    static let areaLeadFraction: Double = 0.10

    /// One row's worth of viewport area — `rowHeight / viewportHeight`, clamped to 0...1.
    /// Degenerate inputs → 0 (hysteresis then falls back to the 10% rule alone).
    static func rowEquivalentArea(viewportHeight: CGFloat, rowHeight: CGFloat) -> Double {
        guard viewportHeight > 0, rowHeight > 0 else { return 0 }
        return Double(min(1, max(0, rowHeight / viewportHeight)))
    }

    /// Pick the active bucket index from per-bucket visible areas.
    ///
    /// - `areasByBucket`: bucket index → visible area (only positive entries matter).
    /// - `currentBucketIndex`: sticky selection, or nil to take the absolute maximum.
    /// - `areaLeadFraction`: relative lead vs total visible area (default 10%).
    /// - `rowEquivalentArea`: absolute lead that also unlocks a switch (one row of viewport area).
    ///
    /// Returns nil when no bucket has positive area. On a clean lead with no sticky current, returns the max.
    /// On a tie for the maximum, prefers `currentBucketIndex` when it is among the tied leaders, else the
    /// lowest index (stable, fail-closed).
    static func selectBucket(areasByBucket: [Int: Double],
                             currentBucketIndex: Int?,
                             areaLeadFraction: Double = StreamBucketAreaDominance.areaLeadFraction,
                             rowEquivalentArea: Double) -> Int? {
        let positive = areasByBucket.filter { $0.value > 0 }
        guard !positive.isEmpty else { return nil }

        let total = positive.values.reduce(0, +)
        let maxArea = positive.values.max() ?? 0
        let leaders = positive.filter { $0.value == maxArea }.map(\.key).sorted()
        guard let absoluteBest = leaders.first else { return nil }

        // No sticky current, or current has left the viewport entirely → take the leader.
        guard let current = currentBucketIndex,
              let currentArea = positive[current], currentArea > 0 else {
            if let current = currentBucketIndex, leaders.contains(current) { return current }
            return absoluteBest
        }

        if absoluteBest == current || leaders.contains(current) {
            return current
        }

        let lead = maxArea - currentArea
        let threshold = max(areaLeadFraction * total, rowEquivalentArea)
        // "Clearly leads" — strict when threshold is 0 so a microscopic lead still switches; otherwise require
        // lead ≥ threshold so exact ties and sub-threshold wobble keep the current bucket.
        if threshold <= 0 {
            return lead > 0 ? absoluteBest : current
        }
        return lead >= threshold ? absoluteBest : current
    }
}
