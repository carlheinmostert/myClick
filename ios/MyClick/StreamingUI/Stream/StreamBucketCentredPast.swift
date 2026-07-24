import Foundation

// MARK: - StreamBucketCentredPast — geometric spotlight commitment (pure)
//
// AN-T8 (2026-07-23): the Stream grid spotlights ONE day-period bucket at a time. The PREVIOUS model picked
// the bucket with the most VISIBLE PIXEL AREA (StreamBucketAreaDominance) every scroll tick. That model is
// chronically fragile for SMALL buckets (1–3 photos): a small bucket is small BY DEFINITION, so it is almost
// never the area leader while a larger neighbour shares the viewport — it either never lights, or lights then
// immediately unlights ("hunt"). No threshold tuning fixes this; it is the model.
//
// The centred-past model is GEOMETRIC: the lit bucket is whichever day-period owns a cell on the viewport's
// vertical CENTRE row. Stickiness is therefore tied to POSITION, not area — a 1-photo bucket stays lit exactly
// as long as a 12-photo bucket: until its cells are no longer on the centre row. The user can stop scrolling
// and look at any bucket, regardless of size.
//
// CO-ROW ADVANCE: in a multi-column grid, two buckets can SHARE a centre row (e.g. a 1-photo bucket in column 0
// beside a 2-photo bucket in columns 1–2). They cannot be separated by position, so the only way to light BOTH
// is to advance through them in feed order while they share the row — stepping one bucket index in the scroll
// direction each tick until the row's buckets are exhausted. This is why the caller passes the full SET of
// centre-row bucket indices plus scroll direction, not a single bucket. Both co-row buckets light, in order,
// no skip and no shield — the two failure modes that earlier single-cell probes produced (a big neighbour
// shielding a small one forever, or the smallest co-row bucket holding forever and skipping its sibling).
//
// Hysteresis is structural: the lit key moves AT MOST ONE index per tick. A far centre bucket can never pull
// the key through intervening buckets (no march); the key only advances when the centre row genuinely changes
// or a co-row bucket is ready to be visited (no skip).
//
// Pure value logic — no UIKit, no view, no store. The caller supplies the centre-row bucket indices (resolved
// off the grid's live cell frames), the sticky current index, and the scroll direction.

enum StreamBucketCentredPast {

    /// Pick the active bucket index from the centre-row buckets, the sticky current, and scroll direction.
    ///
    /// - `centreRowBucketIndices`: the INDICES of every bucket with a cell on the viewport's vertical centre
    ///   row, sorted ascending. Empty ⇒ the centre is in a gap / under-filled feed → hold the current.
    /// - `currentBucketIndex`: the sticky lit bucket index, or nil to seed.
    /// - `scrollDirection`: `+1` when scrolling down (toward older / higher item index), `-1` up (newer), `0`
    ///   at rest. Drives co-row advance direction so co-row buckets are visited in feed order.
    ///
    /// Returns nil only when the centre is empty AND there is no current. Otherwise moves at most ONE index:
    /// co-row advance when the current shares the centre row with a sibling in the scroll direction; else a
    /// one-step walk toward the nearest centre bucket (no A→C skip — intervening buckets light in turn).
    static func selectBucket(centreRowBucketIndices: [Int],
                             currentBucketIndex: Int?,
                             scrollDirection: Int) -> Int? {
        let centre = Set(centreRowBucketIndices)
        guard !centre.isEmpty else { return currentBucketIndex }
        guard let current = currentBucketIndex else {
            // Seed: take the smallest index on the centre row (deterministic).
            return centreRowBucketIndices.min()
        }

        if centre.contains(current) {
            // Co-row advance: the current is lit AND shares the centre row. Step one index in the scroll
            // direction if that sibling is ALSO on this row — visiting co-row buckets in feed order. Without
            // this, a co-row bucket would never light (the current holds until the row scrolls away, then the
            // next row's bucket takes over, skipping the co-row sibling).
            let dir = scrollDirection
            if dir != 0 {
                let next = current + dir
                if centre.contains(next) {
                    return next
                }
            }
            return current   // hold (co-row sibling not present, or at rest)
        }

        // The current is NOT on the centre row → step one index toward the nearest centre bucket. This walks
        // through any intervening bucket in turn (it becomes the centre row as the scroll continues), so the
        // key never jumps past a middle bucket.
        guard let nearest = centre.min(by: { abs($0 - current) < abs($1 - current) }) else { return current }
        return current + (nearest > current ? 1 : -1)
    }
}
