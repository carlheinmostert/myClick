import Foundation

// MARK: - StreamBucketPosition — a flat item index → its "# / total" within its day-period bucket (pure)
//
// The continuous Stream grid lays every photo out in one flowing strip, but the underlying data is grouped
// into day-period buckets (Morning / Afternoon / Evening — see `StreamDayPeriodBucket`). Each grid cell's
// bottom info bar shows the item's position WITHIN its bucket ("3 / 8") so a reader can feel where one bucket
// ends and the next begins in the otherwise seamless grid.
//
// This is the single home for that mapping — the SAME contiguous-run partition `StreamBucketBoundaries` walks:
// the day-period buckets are a partition of the time-sorted feed, so bucket i owns the flat item slots
// `[base, base + count)`. Given the per-bucket counts (feed order) and a flat item index, this returns the
// 1-based offset within that bucket and the bucket's size. Pure arithmetic — no UIKit, no view, no store, no
// clock, no protocol/EXIF seam.
//
// CONVENTIONS (aligned with `StreamBucketBoundaries`)
//   • Zero-count buckets own no item range: they are skipped and never claim an item.
//   • A negative or past-the-end item index resolves to nil (the caller then renders no position) rather than
//     crashing — fail-closed, documented.
enum StreamBucketPosition {

    /// The 1-based position of `itemIndex` within its bucket, and the bucket's total, given the per-bucket item
    /// counts in feed order. Returns nil for a negative index or one at/after the total (a stale callback after
    /// a shrink), and for an empty count list.
    static func resolve(itemIndex: Int, clusterCounts: [Int]) -> (index: Int, total: Int)? {
        guard itemIndex >= 0 else { return nil }
        var base = 0
        for count in clusterCounts {
            let c = max(0, count)
            if c == 0 { continue }               // a zero-count bucket owns no item range
            if itemIndex < base + c {
                return (index: itemIndex - base + 1, total: c)
            }
            base += c
        }
        return nil                                // itemIndex is past the last populated item
    }
}
