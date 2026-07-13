import CoreGraphics

// MARK: - StreamBucketBoundaries — bucket sizes → boundary positions (pure value logic)
//
// The continuous Stream grid lays every photo out in one flowing strip, but the underlying data is grouped
// into day-period buckets (Morning / Afternoon / Evening — see `StreamDayPeriodBucket`). Three readers need to
// know WHERE one bucket ends and the next begins, expressed against the flat item list:
//   • the grid draws a soft break at each bucket start,
//   • the timeline spine drops a tick at each bucket start,
//   • the scrub label names the bucket under the current position.
//
// This is the single home for that mapping so those three can't drift. It is pure arithmetic over the
// per-bucket item counts (the cluster sizes, in feed order) — no UIKit, no view, no store, no clock, no
// protocol/EXIF seam. Everything is derived with a running prefix sum.
//
// CONVENTIONS
//   • A bucket's "start" is the global index of its first item. Bucket 0 always starts at item 0, so it is
//     never reported as an interior boundary.
//   • Zero-count buckets own no item range: they never emit a phantom boundary and never steal an item. A
//     boundary that would land exactly at the total (a trailing empty bucket) is not interior and is dropped.
//   • Out-of-range item indices CLAMP deterministically rather than crash (fail-closed, documented): below 0
//     resolves to the first item's bucket, at/after the total resolves to the last populated bucket.
enum StreamBucketBoundaries {

    /// Total item count, ignoring negative noise in any single count.
    private static func totalItems(_ clusterCounts: [Int]) -> Int {
        clusterCounts.reduce(0) { $0 + max(0, $1) }
    }

    /// Global item indices where a NEW bucket starts, excluding bucket 0 (which always starts at 0).
    /// `clusterCounts` are the per-bucket item counts in feed order. Interior cut points only: values are
    /// strictly between 0 and the total, and consecutive duplicates from zero-count buckets collapse away.
    static func boundaryItemIndices(clusterCounts: [Int]) -> [Int] {
        let total = totalItems(clusterCounts)
        var boundaries: [Int] = []
        var running = 0
        for count in clusterCounts {
            running += max(0, count)
            // Keep only interior starts (0 < running < total); dedupe so an empty bucket, whose start equals
            // its neighbour's, does not repeat a boundary.
            if running > 0, running < total, running != boundaries.last {
                boundaries.append(running)
            }
        }
        return boundaries
    }

    /// Which bucket (0-based) the given global item index falls in. Out-of-range indices clamp: below 0 →
    /// first item; at/after the total → last populated bucket. Zero-count buckets are skipped so they never
    /// claim an item.
    static func bucketIndex(forItem item: Int, clusterCounts: [Int]) -> Int {
        guard !clusterCounts.isEmpty else { return 0 }
        let total = totalItems(clusterCounts)
        // Clamp to the populated item range [0, total-1] before resolving.
        let clamped = min(max(item, 0), max(0, total - 1))
        var running = 0
        var lastPopulated = 0
        for (index, count) in clusterCounts.enumerated() {
            let c = max(0, count)
            if c == 0 { continue }            // a zero-count bucket owns no item range
            lastPopulated = index
            running += c
            if clamped < running { return index }
        }
        // Reached only when every bucket is empty (total 0) — return the last populated (or 0).
        return lastPopulated
    }

    /// Boundary positions as fractions (0…1) of the total item count — for spine tick placement. Empty and
    /// single-bucket inputs have no interior boundary, so this is empty.
    static func bucketFractions(clusterCounts: [Int]) -> [CGFloat] {
        let total = totalItems(clusterCounts)
        guard total > 0 else { return [] }
        return boundaryItemIndices(clusterCounts: clusterCounts).map { CGFloat($0) / CGFloat(total) }
    }
}
