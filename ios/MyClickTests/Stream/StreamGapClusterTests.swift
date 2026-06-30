import XCTest
@testable import MyClick

/// Gap-based ADAPTIVE clustering (replaces the fixed time-rung buckets). These exercise the pure
/// `StreamGapCluster` algorithm + its tunables, plus the model-level decoupling (`clusters()` no longer reads
/// the zoom rung) and the honest span+count cluster label. No SwiftUI, no gesture: pure time math.
final class StreamGapClusterTests: XCTestCase {

    /// A tiny stand-in element carrying just a timestamp (the only thing the clusterer reads).
    private struct Item: Equatable { let id: Int; let at: Date }
    private func items(_ secondsFromBase: [Double], base: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> [Item] {
        secondsFromBase.enumerated().map { Item(id: $0.offset, at: base.addingTimeInterval($0.element)) }
    }

    // MARK: A burst groups into ONE cluster

    func test_burst_groupsIntoOneCluster() {
        // 15 photos within ~2 minutes (the live-notification burst): consecutive gaps ~8s, all under the floor —
        // ONE tight cluster, never sliced.
        let burst = items((0..<15).map { Double($0) * 8 })   // 0,8,16,…,112s — 15 photos over ~2min
        let clusters = StreamGapCluster.cluster(burst, time: { $0.at })
        XCTAssertEqual(clusters.count, 1, "a tight burst is ONE cluster")
        XCTAssertEqual(clusters.first?.elements.count, 15, "the cluster holds every burst photo")
    }

    // MARK: A big gap SPLITS

    func test_bigGap_splitsClusters() {
        // A tight burst, then a long pause (hours), then another tight burst ⇒ exactly two clusters.
        let twoBursts = items(
            (0..<5).map { Double($0) * 6 }                       // burst A: 0,6,12,18,24s
            + (0..<5).map { 3 * 3600 + Double($0) * 6 })          // burst B: +3h, then 6s steps
        let clusters = StreamGapCluster.cluster(twoBursts, time: { $0.at })
        XCTAssertEqual(clusters.count, 2, "a 3-hour pause between two bursts splits them")
        XCTAssertEqual(clusters.map { $0.elements.count }.sorted(), [5, 5], "each burst keeps its 5 photos")
    }

    // MARK: Sparse photos stay ungrouped (each flows alone)

    func test_sparsePhotos_eachFlowAlone() {
        // Five photos hours apart — no two close enough to group. Each is its own cluster (no artificial groups).
        let sparse = items([0, 2 * 3600, 5 * 3600, 9 * 3600, 14 * 3600])
        let clusters = StreamGapCluster.cluster(sparse, time: { $0.at })
        XCTAssertEqual(clusters.count, 5, "far-apart photos are NOT forced into artificial groups")
        XCTAssertTrue(clusters.allSatisfy { $0.elements.count == 1 }, "each sparse photo flows alone")
    }

    // MARK: The ADAPTIVE threshold rides the local rhythm

    func test_adaptiveThreshold_ridesLocalRhythm() {
        // A run with a STEADY 5-minute cadence (well above the 90s floor), then a gap MUCH larger than that
        // local rhythm breaks; a gap merely ~equal to the rhythm does NOT. This is the adaptive (not fixed-clock)
        // behaviour: the same 6-minute gap that is "normal" inside a 5-min-cadence run would have broken a
        // burst whose cadence was seconds.
        let steady = items([0, 300, 600, 900, 1200])             // 5 photos, every 5 min — one run
        let plusNormalGap = steady + items([1500], base: Date(timeIntervalSince1970: 1_700_000_000))
        let c1 = StreamGapCluster.cluster(plusNormalGap, time: { $0.at })
        XCTAssertEqual(c1.count, 1, "a 5-min gap inside a 5-min-cadence run does NOT break it")

        // Now a gap 4× the local rhythm (20 min after a 5-min cadence) breaks.
        let plusBigGap = steady + items([1200 + 20 * 60], base: Date(timeIntervalSince1970: 1_700_000_000))
        let c2 = StreamGapCluster.cluster(plusBigGap, time: { $0.at })
        XCTAssertEqual(c2.count, 2, "a gap far larger than the local 5-min rhythm breaks the run")
    }

    func test_floorHoldsTightBurstTogether_evenWhenAGapIsRelativelyLarge() {
        // Inside a millisecond-cadence burst a gap that is many TIMES the local median (e.g. 1s vs a 50ms median)
        // is still WAY under the absolute floor, so the burst stays ONE cluster — the floor dominates k*median.
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var ts: [Double] = [0]
        for _ in 0..<9 { ts.append(ts.last! + 0.05) }   // 50ms cadence
        ts.append(ts.last! + 1.0)                        // a 1s gap — 20× the median, but < the 90s floor
        for _ in 0..<5 { ts.append(ts.last! + 0.05) }
        let burst = items(ts, base: base)
        let clusters = StreamGapCluster.cluster(burst, time: { $0.at })
        XCTAssertEqual(clusters.count, 1, "the absolute floor holds a tight burst together despite a relative spike")
    }

    func test_tunables_changeSensitivity() {
        // The SAME data clusters differently as the tunables move — proving the exposed dials actually bite.
        // (a) COLD-START cap: two photos 5 minutes apart. The default cold-start cap (8 × 90s = 720s) holds them
        // together (the first gap seeds one run); a tighter cold-start (1 × 90s) breaks them.
        let pair = items([0, 300])
        let defaultClusters = StreamGapCluster.cluster(pair, time: { $0.at })
        XCTAssertEqual(defaultClusters.count, 1, "a 5-min first gap is under the default 720s cold-start cap")

        let tightCold = StreamGapCluster.cluster(pair, time: { $0.at }, coldStartMultiplier: 1)
        XCTAssertEqual(tightCold.count, 2, "tightening the cold-start cap to 90s breaks the 5-min-apart pair")

        // (b) ESTABLISHED-run multiplier: a steady 60s-cadence run, then a 200s gap (~3.3× the cadence). With the
        // default k=3 that breaks (200 > 3×60=180); raising k to 5 (180→300 bar) holds the run together.
        let run = items([0, 60, 120, 180, 380])   // four 60s gaps, then a 200s gap
        XCTAssertEqual(StreamGapCluster.cluster(run, time: { $0.at }).count, 2,
                       "200s > k(3)×60s rhythm ⇒ the run breaks at the default multiplier")
        XCTAssertEqual(StreamGapCluster.cluster(run, time: { $0.at }, breakMultiplier: 5).count, 1,
                       "raising k to 5 (300s bar) holds the steady run together through the 200s gap")
    }

    // MARK: Ordering — newest cluster first, earliest element first within a cluster

    func test_ordering_newestClusterFirst_earliestElementWithin() {
        // Input deliberately shuffled; output must be newest-cluster-first with earliest-first members.
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let early = items([0, 10, 20], base: base)                 // an early burst
        let late = items([3 * 3600, 3 * 3600 + 10], base: base)    // a later burst
        let shuffled = (late + early).shuffled()
        let clusters = StreamGapCluster.cluster(shuffled, time: { $0.at })
        XCTAssertEqual(clusters.count, 2)
        // Newest cluster (the +3h burst) first.
        XCTAssertEqual(clusters.first?.elements.map { $0.id }.sorted(), late.map { $0.id }.sorted())
        // Earliest-first within a cluster (ascending time).
        let firstCluster = clusters.first!.elements
        XCTAssertTrue(zip(firstCluster, firstCluster.dropFirst()).allSatisfy { $0.at <= $1.at },
                      "elements are earliest-first within a cluster")
    }

    func test_emptyAndSingle() {
        XCTAssertTrue(StreamGapCluster.cluster([Item](), time: { $0.at }).isEmpty, "empty input ⇒ no clusters")
        let one = items([0])
        let clusters = StreamGapCluster.cluster(one, time: { $0.at })
        XCTAssertEqual(clusters.count, 1)
        XCTAssertEqual(clusters.first?.elements.count, 1)
    }

    func test_median_isRobust() {
        XCTAssertEqual(StreamGapCluster.median([5]), 5)
        XCTAssertEqual(StreamGapCluster.median([1, 2, 3]), 2)
        XCTAssertEqual(StreamGapCluster.median([1, 2, 3, 4]), 2.5, accuracy: 1e-9)
        // A single huge outlier doesn't drag the median (why we use it, not a mean).
        XCTAssertEqual(StreamGapCluster.median([1, 1, 1, 1, 1000]), 1)
    }
}
