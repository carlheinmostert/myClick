import XCTest
@testable import MyClick

/// Pure AN-T8 centred-past rule: the lit bucket is whichever day-period owns a cell on the viewport's vertical
/// CENTRE row, committed one-index-per-tick and advancing through CO-ROW buckets (two buckets sharing a grid
/// row) in feed order via scroll direction. Stickiness is GEOMETRIC (position), not area-based — so a 1–2 photo
/// bucket is exactly as sticky as a large one. No UIKit — just the index arithmetic the spotlight commits on.
final class StreamBucketCentredPastTests: XCTestCase {

    // MARK: - Basics

    func test_selectBucket_noCurrent_seedsOnSmallestCentre() {
        XCTAssertEqual(
            StreamBucketCentredPast.selectBucket(centreRowBucketIndices: [1], currentBucketIndex: nil, scrollDirection: 1),
            1)
    }

    func test_selectBucket_emptyCentre_holdsCurrent() {
        XCTAssertEqual(
            StreamBucketCentredPast.selectBucket(centreRowBucketIndices: [], currentBucketIndex: 2, scrollDirection: 1),
            2)
    }

    func test_selectBucket_centreIsCurrent_holdsAtRest() {
        XCTAssertEqual(
            StreamBucketCentredPast.selectBucket(centreRowBucketIndices: [2], currentBucketIndex: 2, scrollDirection: 0),
            2)
    }

    // MARK: - The hunt: a still finger on a flat viewport must not march

    /// The device hunt (build 2116 @ 4ccff65e) was a runaway walk under area-dominance. Under centred-past, a
    /// still finger (direction 0) keeps the centre row constant → the key holds.
    func test_selectBucket_stillCentre_doesNotMarch() {
        var current: Int? = 4
        var moved = false
        for _ in 0..<10 {
            let next = StreamBucketCentredPast.selectBucket(centreRowBucketIndices: [4],
                                                            currentBucketIndex: current,
                                                            scrollDirection: 0)
            if next != current { moved = true }
            current = next
        }
        XCTAssertFalse(moved, "a centred bucket that doesn't flip must not march the spotlight")
    }

    // MARK: - The user's reported skip: co-row buckets must ALL light in feed order

    /// THE REPORTED CASE (3-col grid): A(9) → B(6) → row N: [C(1, col 0) | D(2, cols 1–2)] → E(9). C and D
    /// share row N. The transition A→B→C is smooth, but D was skipped: an earlier "fewest-cells" probe held C
    /// forever (it had the fewest cells on the row), so the spotlight jumped C→E when the row scrolled off.
    /// Co-row advance fixes it: when C is lit and shares the centre row with D, stepping down (dir +1) lights D.
    func test_selectBucket_coRowBucketSiblings_allLightInOrder() {
        // Row N has buckets [2, 3] (C and D). Start lit on C (index 2), scrolling down (dir +1).
        // Tick 1: C is on the row, D (3) is also on the row → advance to D.
        let d = StreamBucketCentredPast.selectBucket(centreRowBucketIndices: [2, 3], currentBucketIndex: 2, scrollDirection: 1)
        XCTAssertEqual(d, 3, "co-row sibling D must light when scrolling down while C shares the centre row")
        // Tick 2: D is lit, still on the row; C is the reverse sibling — scrolling further down, no +1 sibling
        // on the row → hold D.
        let hold = StreamBucketCentredPast.selectBucket(centreRowBucketIndices: [2, 3], currentBucketIndex: 3, scrollDirection: 1)
        XCTAssertEqual(hold, 3, "once D is lit, it holds until the centre row changes")
    }

    /// Reversing through a co-row pair visits them in the opposite order (D → C when scrolling up).
    func test_selectBucket_coRow_reverseVisitsInOppositeOrder() {
        let c = StreamBucketCentredPast.selectBucket(centreRowBucketIndices: [2, 3], currentBucketIndex: 3, scrollDirection: -1)
        XCTAssertEqual(c, 2, "co-row sibling C must light when scrolling up while D shares the centre row")
    }

    // MARK: - The magnet case: a co-row small bucket is no longer shielded

    /// A small bucket (index 1) co-row with a big bucket (index 2): both are on the centre row. The rule must
    /// light the small one when reached in feed order — never shielded by the big co-row bucket.
    func test_selectBucket_coRowSmallBucket_isNotShielded() {
        // Scrolling down into the row: current 0, row [1, 2] → step to 1 (nearest), then 1→2 via co-row advance.
        let first = StreamBucketCentredPast.selectBucket(centreRowBucketIndices: [1, 2], currentBucketIndex: 0, scrollDirection: 1)
        XCTAssertEqual(first, 1, "step one index toward the nearest centre bucket — the small one")
        let second = StreamBucketCentredPast.selectBucket(centreRowBucketIndices: [1, 2], currentBucketIndex: 1, scrollDirection: 1)
        XCTAssertEqual(second, 2, "then co-row advance to the big sibling — small was lit, not shielded")
    }

    // MARK: - Full scroll simulation: every bucket must light, no skip

    /// Reconstruct the user's layout as a row-by-row centre sequence and assert every bucket is visited.
    func test_selectBucket_fullScrollDown_userScenario_noSkip() {
        // A(9)=3 rows, B(6)=2 rows, row N=[C(1),D(2)], E(9)=3 rows. Centre-row bucket sets as the scroll moves:
        let rows: [(centre: [Int], dir: Int)] = [
            ([0], 1), ([0], 1), ([0], 1),   // A
            ([1], 1), ([1], 1),              // B
            ([2, 3], 1),                     // row N: C and D co-row — C lights, then D
            ([2, 3], 1),                     // dwell so D lights
            ([4], 1), ([4], 1), ([4], 1),    // E
        ]
        var current: Int? = nil
        var lit: [Int] = []
        for r in rows {
            let n = StreamBucketCentredPast.selectBucket(centreRowBucketIndices: r.centre,
                                                         currentBucketIndex: current,
                                                         scrollDirection: r.dir)
            if n != current, let nv = n { lit.append(nv) }
            current = n
        }
        XCTAssertEqual(lit, [0, 1, 2, 3, 4],
                       "the full A→B→C→D→E scroll must visit every bucket, including both co-row siblings C and D")
    }

    // MARK: - Anti-jump: a far centre bucket is walked toward one index at a time

    func test_selectBucket_farCentre_walksOneStep() {
        let next = StreamBucketCentredPast.selectBucket(centreRowBucketIndices: [5], currentBucketIndex: 0, scrollDirection: 1)
        XCTAssertEqual(next, 1, "a far centre bucket is walked toward one index per tick, not leapt to")
    }
}
