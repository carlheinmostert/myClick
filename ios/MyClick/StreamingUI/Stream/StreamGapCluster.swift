import Foundation

// MARK: - StreamGapCluster — gap-based ADAPTIVE clustering (replaces fixed time-rung buckets)
//
// The Stream used to group photos by a FIXED clock window keyed off the zoom rung (10-min / 30-min / day
// buckets — `Int(uploadedAt / bucketSeconds)`). That is an arbitrary grid that fights bursty real data: a
// 23-photo burst inside two minutes gets sliced across whichever 10-min boundary it happens to straddle, while
// a single photo every few hours gets a lonely bucket each.
//
// This replaces it with grouping that EMERGES FROM THE DATA'S OWN RHYTHM. We sort by time, walk consecutive
// photos, and start a NEW cluster only when the gap to the next photo is "meaningfully larger than the LOCAL
// rhythm" — adaptive, not a fixed clock window. A burst (many photos, tiny gaps) becomes ONE tight cluster;
// sparse photos far apart each flow as their own cluster instead of being forced into an artificial group.
//
// DECOUPLED FROM ZOOM. The result depends ONLY on the photos' timestamps + the tunables below — never on the
// zoom rung / `bucketSeconds`. Zooming changes the photo SIZE, not the grouping, so the clusters are STABLE as
// you pinch (the whole point of the model change).
//
// PRIVACY: pure time math over already-listed entries. No store, no clock-now, no server seam, no protocol.

/// The exposed tunables for the adaptive gap rule — Carl dials these on real data (single home so the two
/// readers can't drift). Within an ESTABLISHED run (≥1 prior gap) a new cluster starts when the gap to the next
/// photo exceeds `max(absoluteFloorSeconds, breakMultiplier * rollingMedianGap)` over a window of the last
/// `medianWindow` gaps. So the threshold RIDES the local rhythm: inside a burst the rolling median is tiny (the
/// floor dominates and holds it together); inside a slower steady run the median is larger, so the bar to "still
/// the same run" rises with the established cadence. A run's FIRST gap (no rhythm yet) is governed by the
/// `coldStartMultiplier` cap so a steady run can establish its cadence instead of auto-splitting.
///
/// PRIVACY: a pure on-device grouping dial. Never a server seam, never EXIF/XMP, never a protocol value.
enum StreamClusterTuning {

    /// `k` — the BREAK MULTIPLIER. Inside an established run a gap breaks the cluster when it is more than `k`
    /// times the local rolling median gap. Higher ⇒ fewer, larger clusters (more tolerant of a pause before
    /// splitting); lower ⇒ more, tighter clusters. 3.0 is a sane default: a gap 3× the local cadence reads as a
    /// genuine break in the run, not just jitter inside it.
    static let breakMultiplier: Double = 3.0

    /// The ABSOLUTE FLOOR (seconds) the adaptive threshold can never go below — so a burst with a near-zero
    /// median (rapid-fire frames milliseconds apart) doesn't split on a trivially-larger-but-still-tiny gap. The
    /// effective break threshold is `max(absoluteFloorSeconds, k * median)`; inside a tight burst the floor
    /// dominates, holding the whole burst as ONE cluster. 90s ⇒ photos within ~1.5 min of each other never
    /// split on rhythm alone.
    static let absoluteFloorSeconds: Double = 90

    /// The COLD-START multiplier. A run's FIRST gap has no established rhythm to ride, so a flat `floor` rule
    /// would either auto-attach (merging clearly-sparse photos) or — for any cadence above the floor — auto-break
    /// (never letting a steady slower run form). We split the difference: a run's first gap breaks only if it
    /// exceeds `coldStartMultiplier * floor` — so a pair up to ~`coldStartMultiplier`×90s apart starts a run
    /// together (establishing its cadence), while a genuinely sparse jump (hours) still breaks immediately. 8.0 ⇒
    /// a first gap up to ~12 min seeds a run; a wider jump is its own cluster.
    static let coldStartMultiplier: Double = 8.0

    /// The ROLLING WINDOW (number of recent gaps) the median is taken over — so the "local rhythm" is genuinely
    /// LOCAL (the last handful of gaps), not the whole-feed median, which would be dragged around by far-apart
    /// sparse photos. 5 keeps the median responsive to the current run's cadence while still robust to a single
    /// outlier gap. Clamped to >= 1 by the algorithm.
    static let medianWindow: Int = 5
}

/// A single contiguous run of photos that the gap rule kept together. Carries a STABLE identity (`key`) so the
/// rendering layer (the eager `ClusterBlock` and the `UICollectionView` section) can diff cleanly as the feed
/// churns, plus the cluster's TRUE span (`firstAt`...`lastAt`) the honest header label reads.
struct StreamCluster<Element> {
    /// A STABLE integer key for this cluster — the index, in the FULL sorted-descending visible order, of the
    /// cluster's HEAD (newest) element. The head is the cluster's stable anchor (a burst's newest photo doesn't
    /// move as older photos arrive below it), so this key changes only when the cluster's head changes — exactly
    /// the diff signal the renderers want. Replaces the old `Int(uploadedAt / bucketSeconds)` clock key.
    let key: Int
    /// The cluster's elements, EARLIEST-FIRST within the cluster (matching the old `clusters()` contract, so the
    /// grid lays them out left-to-right oldest→newest within a bucket). Never empty.
    let elements: [Element]
}

enum StreamGapCluster {

    /// Cluster `items` by the adaptive gap rule. `time` projects each item to its instant; the result is
    /// NEWEST-CLUSTER-FIRST (top = Now, matching the feed + spine), and within each cluster the elements are
    /// EARLIEST-FIRST (left = oldest). The `key` of each cluster is the head element's index in the full
    /// newest-first order, a stable diff anchor.
    ///
    /// THE RULE (decoupled from zoom): sort ascending by time, walk consecutive gaps, maintain a rolling median
    /// over the last `medianWindow` gaps of the CURRENT run, and START A NEW CLUSTER when a gap is "meaningfully
    /// larger than the local rhythm":
    ///   - ESTABLISHED run (≥1 prior gap in this run): break when `gap > max(floor, k * rollingMedian)`. A
    ///     burst's gaps are tiny so the floor dominates and holds it together; a slower steady run's median is
    ///     larger so the bar rises with its cadence; a sparse jump far exceeds both terms and breaks.
    ///   - COLD START (the run's FIRST gap, no rhythm yet): break only when `gap > coldStartMultiplier * floor`,
    ///     so a steady slower run can establish its cadence (the first two photos cluster) while a genuinely
    ///     sparse jump still breaks immediately.
    static func cluster<Element>(_ items: [Element],
                                 time: (Element) -> Date,
                                 breakMultiplier: Double = StreamClusterTuning.breakMultiplier,
                                 absoluteFloorSeconds: Double = StreamClusterTuning.absoluteFloorSeconds,
                                 coldStartMultiplier: Double = StreamClusterTuning.coldStartMultiplier,
                                 medianWindow: Int = StreamClusterTuning.medianWindow) -> [StreamCluster<Element>] {
        guard !items.isEmpty else { return [] }

        // Sort ASCENDING (oldest first) for the walk; we flip to newest-first at the end.
        let ascending = items.sorted { time($0) < time($1) }

        let window = max(1, medianWindow)
        let k = max(0, breakMultiplier)
        let floor = max(0, absoluteFloorSeconds)
        let coldStart = max(1, coldStartMultiplier)

        // Accumulate runs of consecutive items, breaking when the gap exceeds the adaptive threshold.
        var runs: [[Element]] = []
        var current: [Element] = [ascending[0]]
        var recentGaps: [Double] = []   // the rolling window of inter-photo gaps WITHIN the current run

        for i in 1..<ascending.count {
            let gap = time(ascending[i]).timeIntervalSince(time(ascending[i - 1]))
            // The break bar: an ESTABLISHED run rides `max(floor, k*median)`; a run's FIRST gap (no rhythm yet)
            // rides the more generous cold-start cap so a steady slower run can establish its cadence rather than
            // auto-splitting on every gap above the floor.
            let threshold: Double
            if recentGaps.isEmpty {
                threshold = coldStart * floor
            } else {
                threshold = Swift.max(floor, k * Self.median(recentGaps))
            }
            let isBreak = gap > threshold
            if isBreak {
                runs.append(current)
                current = [ascending[i]]
                recentGaps = []   // a break resets the local rhythm: the next run's cadence is its own
            } else {
                current.append(ascending[i])
                // Roll the gap into the current run's local-rhythm window (only attached gaps count toward the
                // rhythm — a break gap never pollutes the next run's baseline). Keep only the last `window`.
                recentGaps.append(gap)
                if recentGaps.count > window { recentGaps.removeFirst(recentGaps.count - window) }
            }
        }
        runs.append(current)

        // Flip to NEWEST-CLUSTER-FIRST and assign each cluster a stable head-index key. The head index is taken
        // in the newest-first FLAT order (so it matches the spine / `model.visible` ordering the renderers use).
        let newestFirst = runs.reversed().map { Array($0) }   // each run stays earliest-first internally
        var clusters: [StreamCluster<Element>] = []
        var flatIndex = 0
        for run in newestFirst {
            // The HEAD (newest) of a run is its LAST element (the run is earliest-first); its index in the
            // newest-first flat order is the running `flatIndex` (the cluster's first slot from the top).
            let key = flatIndex
            clusters.append(StreamCluster(key: key, elements: run))
            flatIndex += run.count
        }
        return clusters
    }

    /// The median of a non-empty list of gaps (seconds). Even counts average the two middle values. Robust to a
    /// single outlier gap, which is exactly why the local rhythm is a MEDIAN, not a mean.
    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let n = sorted.count
        if n % 2 == 1 { return sorted[n / 2] }
        return (sorted[n / 2 - 1] + sorted[n / 2]) / 2
    }
}
