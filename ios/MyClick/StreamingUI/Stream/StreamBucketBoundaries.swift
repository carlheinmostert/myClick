// MARK: - StreamBucketBoundaries — bucket sizes → the bucket owning an item (pure value logic)
//
// The continuous Stream grid lays every photo out in one flowing strip (X59: no bucket sections, no header
// lines, no per-bucket gaps — see `StreamGridLayout`), but the underlying data is grouped into day-period
// buckets (Morning / Afternoon / Evening — see `StreamDayPeriodBucket`). Since the layout itself draws no
// bucket seam, TWO readers need this mapping: the scrub cue names the bucket under the current scroll position
// ("Yesterday · Evening · 2 photos" — `StreamViewModel.scrubBucketLabel`), and the current-group spotlight
// (`refreshCurrentTopGroup`) resolves its group through the same call.
//
// SHARING THIS CALL DOES NOT BY ITSELF KEEP THEM IN STEP — an earlier version of this note claimed it did. This
// is a pure function of an ITEM INDEX, so it is only as coherent as the index its two callers arrive with. Both
// must derive that index from the same scroll axis (the INDEX-axis `TimelineSpineGeometry.viewportTopFraction`
// the grid publishes onto `StreamSpineScrollBridge.fraction`). While the spotlight was instead fed the
// points-axis `autoTrackFraction`, both callers used this same function and still named different buckets on a
// masonry feed. The guarantee is conditional: same item index in ⇒ same bucket out.
//
// This is the single home for that mapping. It is pure arithmetic over the per-bucket item counts (the cluster
// sizes, in feed order) — no UIKit, no view, no store, no clock, no protocol/EXIF seam. Everything is derived
// with a running prefix sum.
//
// AF71 (2026-07-17) removed `bucketFractions` and the spine's faint bucket-boundary hairlines it fed: the seams
// only ever rendered zoomed out, and read as irregular noise in the gutter rather than as grouping. Naming the
// bucket in words carries that job now.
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

    /// Global item index where `bucket` starts (first photo of that day-period), or nil when the bucket is
    /// out of range or empty. Used by AN-T8 sticky-flick snap to land a bucket EDGE under the viewport-top
    /// guide. Zero-count buckets never emit a start.
    static func startItemIndex(ofBucket bucket: Int, clusterCounts: [Int]) -> Int? {
        guard bucket >= 0, bucket < clusterCounts.count else { return nil }
        let count = max(0, clusterCounts[bucket])
        guard count > 0 else { return nil }
        var running = 0
        for i in 0..<bucket {
            running += max(0, clusterCounts[i])
        }
        return running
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
}
