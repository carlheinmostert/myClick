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
// ~10% of the total visible photo area. (A one-row absolute bar used to ALSO gate the switch via max() — that
// blocked 1–3 photo middle periods that never lead by a full row while a large neighbour still peeks.)
//
// MUST-VISIT (AN-T5 skip-over, 2026-07-22): never jump A→C while intervening bucket B still has visible area.
// Step one index toward the area leader so every scrolled-through period can become the lit bucket. Carl
// confirmed skipped photos are typically a small middle period of 1–3 photos between two larger lit periods.
//
// SMALL-BUCKET STICKINESS (AN34 / AN-T8 settle floor): once a 1–2 photo bucket is lit (often via must-visit),
// a neighbour already fills most of the viewport. A leave-lead bar alone is vapor here — even ~30% of total
// is cleared by the same geometry that forced must-visit entry, so the small bucket flashes on then
// immediately off. Real stickiness on SETTLE: while that small sticky current still owns
// ≥ `smallBucketStayAreaFraction` of total visible photo area ("meaningfully on screen"), stay lit
// regardless of neighbour lead. Only when it shrinks below that floor do we yield to the area leader.
// Mid-scroll hunting with 4+ thin buckets is handled separately by AN-T8 freeze-while-moving + sticky flick
// (`StreamSpotlightScrollIntent`) — do not rely on this floor alone during motion.
//
// Pure value logic — no UIKit, no view, no store. Callers supply already-aggregated per-bucket areas (same
// units — typically viewport-area shares from `ViewTimeAreaShare`) and the sticky current index.

enum StreamBucketAreaDominance {

    /// Challenger must lead the current bucket by this fraction of the TOTAL visible photo area before a switch
    /// when the sticky current is a normal-sized bucket.
    static let areaLeadFraction: Double = 0.10

    /// Buckets at or below this photo count use stay-while-visible stickiness when deciding whether to leave.
    static let smallBucketMaxPhotos: Int = 2

    /// While a 1–2 photo sticky current still owns at least this fraction of TOTAL visible photo area, do not
    /// leave — even if a neighbour already leads by more than the normal leave bar. Covers the must-visit
    /// entry geometry where the large neighbour is already dominant on the tick that lights the small middle.
    static let smallBucketStayAreaFraction: Double = 0.12

    /// One row's worth of viewport area — `rowHeight / viewportHeight`, clamped to 0...1.
    /// Degenerate inputs → 0. Retained for callers / diagnostics; hysteresis no longer hardens on this bar
    /// (AN-T5: the max(10%, one-row) gate skipped small middle periods).
    static func rowEquivalentArea(viewportHeight: CGFloat, rowHeight: CGFloat) -> Double {
        guard viewportHeight > 0, rowHeight > 0 else { return 0 }
        return Double(min(1, max(0, rowHeight / viewportHeight)))
    }

    /// Pick the active bucket index from per-bucket visible areas.
    ///
    /// - `areasByBucket`: bucket index → visible area (only positive entries matter).
    /// - `currentBucketIndex`: sticky selection, or nil to take the absolute maximum.
    /// - `areaLeadFraction`: relative lead vs total visible area for normal buckets (default 10%).
    /// - `rowEquivalentArea`: retained for API compatibility; not used to harden the switch threshold.
    /// - `photoCountsByBucket`: bucket index → photo count. When the sticky current has
    ///   `≤ smallBucketMaxPhotos` photos, leave is gated by `smallBucketStayAreaFraction` (stay while
    ///   meaningfully visible), not by a neighbour-lead percentage.
    ///
    /// Returns nil when no bucket has positive area. On a clean lead with no sticky current, returns the max.
    /// On a tie for the maximum, prefers `currentBucketIndex` when it is among the tied leaders, else the
    /// lowest index (stable, fail-closed). Never jumps over a still-visible intervening bucket index.
    static func selectBucket(areasByBucket: [Int: Double],
                             currentBucketIndex: Int?,
                             areaLeadFraction: Double = StreamBucketAreaDominance.areaLeadFraction,
                             rowEquivalentArea: Double,
                             photoCountsByBucket: [Int: Int] = [:],
                             smallBucketMaxPhotos: Int = StreamBucketAreaDominance.smallBucketMaxPhotos,
                             smallBucketStayAreaFraction: Double = StreamBucketAreaDominance.smallBucketStayAreaFraction) -> Int? {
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

        // Must-visit: never A→C-skip a still-visible middle bucket (AN-T5).
        // Entry into the middle is intentionally NOT gated by small-bucket stay — stickiness
        // applies only when deciding whether to LEAVE an already-lit small current.
        if abs(absoluteBest - current) > 1 {
            let step = current + (absoluteBest > current ? 1 : -1)
            if let stepArea = positive[step], stepArea > 0 {
                return step
            }
        }

        let currentPhotoCount = photoCountsByBucket[current] ?? Int.max
        if currentPhotoCount <= smallBucketMaxPhotos {
            // Stay while the small bucket itself is still meaningfully on screen. Neighbour-lead bars
            // (10% or the old 30%) are vapor here: must-visit often lights B while C already leads by ≥30%.
            let stayFloor = smallBucketStayAreaFraction * total
            if currentArea >= stayFloor {
                return current
            }
            // Below the floor — yield to the area leader (adjacent path already ensured; no A→C skip).
            return absoluteBest
        }

        let lead = maxArea - currentArea
        // Soft hysteresis: fraction of visible photo area. `rowEquivalentArea` is intentionally unused here —
        // requiring a full row of lead made 1–3 photo middle periods impossible to light while a neighbour peeked.
        let threshold = areaLeadFraction * total
        _ = rowEquivalentArea
        // "Clearly leads" — strict when threshold is 0 so a microscopic lead still switches; otherwise require
        // lead ≥ threshold so exact ties and sub-threshold wobble keep the current bucket.
        if threshold <= 0 {
            return lead > 0 ? absoluteBest : current
        }
        return lead >= threshold ? absoluteBest : current
    }
}
