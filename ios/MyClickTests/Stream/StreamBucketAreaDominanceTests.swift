import XCTest
@testable import MyClick

/// Pure AN-T5 / OCD48 rule: active Stream bucket = most visible pixel area, with hysteresis so near-ties do
/// not flicker. No UIKit — just the select/row-equivalent arithmetic the spotlight + scrub caption share.
final class StreamBucketAreaDominanceTests: XCTestCase {

    // MARK: - Dominance (no sticky current)

    func test_selectBucket_picksLargestArea() {
        let areas = [0: 0.20, 1: 0.55, 2: 0.10]
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: nil,
                                                   rowEquivalentArea: 0.15),
            1)
    }

    func test_selectBucket_emptyAreas_returnsNil() {
        XCTAssertNil(
            StreamBucketAreaDominance.selectBucket(areasByBucket: [:],
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.1))
        XCTAssertNil(
            StreamBucketAreaDominance.selectBucket(areasByBucket: [0: 0, 1: 0],
                                                   currentBucketIndex: nil,
                                                   rowEquivalentArea: 0.1))
    }

    // MARK: - Straddle — next bucket already dominates while previous still peeks

    /// THE DEVICE BUG: previous bucket still owns the top cell (peeking), but the next bucket fills most of
    /// the viewport. Area dominance must switch even though a top-item rule would keep the old bucket.
    func test_selectBucket_straddle_switchesToDominantChallenger() {
        // Bucket 0 peeks (~12%); bucket 1 fills ~70%; bucket 2 a sliver.
        // Lead 0.58 ≥ max(10% of 0.87 ≈ 0.087, one-row ≈ 0.25).
        let areas = [0: 0.12, 1: 0.70, 2: 0.05]
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.25),
            1,
            "challenger leads by 0.58 ≥ max(10% of total, one row) — must leave the peeking bucket")
    }

    // MARK: - Hysteresis — no flip-flop on near ties

    func test_selectBucket_hysteresis_keepsCurrentWhenLeadIsSmall() {
        // Challenger ahead by only ~3% of total visible area — below 10% and below one-row (0.25).
        let areas = [0: 0.40, 1: 0.43]
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.25),
            0,
            "sub-threshold lead must not flip the spotlight")
    }

    func test_selectBucket_hysteresis_switchesWhenLeadClearsTenPercent() {
        let areas = [0: 0.40, 1: 0.52] // lead 0.12; total 0.92 → 10% = 0.092
        // AN-T5: rowEquivalent no longer hardens the bar — 10% of total alone unlocks.
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.50),
            1,
            "lead 0.12 ≥ 10% of total switches even when a large rowEquivalent is passed")
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.05),
            1,
            "lead 0.12 ≥ 10% of total unlocks the switch")
    }

    // MARK: - Must-visit — never A→C skip a small middle period (AN-T5)

    /// Device Fail (build 2074): sticky on large bucket A, area leader jumps to C while small middle B
    /// (1–3 photos) still has visible area — B was never lit. Must step A→B first.
    func test_selectBucket_mustVisit_stepsThroughSmallMiddleBucket() {
        // A peeking, small B still on screen, C already area-dominant.
        // Lead C over A is huge, but B must light before C.
        let areas = [0: 0.10, 1: 0.25, 2: 0.55]
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.25),
            1,
            "must not jump A→C while intervening B still has positive area")
    }

    /// After must-visit lands on a LARGE middle B, a clear lead for C may then take over (adjacent hysteresis).
    func test_selectBucket_mustVisit_thenAdjacentCanAdvanceToLeader() {
        let areas = [0: 0.10, 1: 0.25, 2: 0.55] // lead C−B = 0.30 ≥ 10% of 0.90
        let counts = [0: 8, 1: 6, 2: 10] // middle is NOT a 1–2 photo bucket
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 1,
                                                   rowEquivalentArea: 0.25,
                                                   photoCountsByBucket: counts),
            2,
            "once sticky on a normal-sized middle bucket, a clear adjacent lead advances to C")
    }

    // MARK: - Small-bucket stickiness (AN34 / AN-T8)

    /// Device follow-up (build 2089): 1–2 photo buckets light via must-visit then immediately un-light because
    /// a large neighbour already clears the 10% leave bar. Sticky leave requires ~30% lead.
    func test_selectBucket_smallBucket_staysLitWhenNeighbourLeadIsOnlyFifteenPercent() {
        // Sticky on 2-photo middle B (0.25); C leads by 0.15 → 16.7% of total 0.90 — clears 10%, not 30%.
        let areas = [0: 0.10, 1: 0.25, 2: 0.40]
        let counts = [0: 10, 1: 2, 2: 12]
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 1,
                                                   rowEquivalentArea: 0.25,
                                                   photoCountsByBucket: counts),
            1,
            "1–2 photo sticky current must not flicker off on a sub-30% neighbour lead")
    }

    func test_selectBucket_smallBucket_leavesWhenNeighbourClearsThirtyPercent() {
        let areas = [0: 0.05, 1: 0.20, 2: 0.55] // lead 0.35 ≥ 30% of 0.80
        let counts = [0: 10, 1: 1, 2: 12]
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 1,
                                                   rowEquivalentArea: 0.25,
                                                   photoCountsByBucket: counts),
            2,
            "even a 1-photo sticky current yields once the neighbour clearly dominates (~30%)")
    }

    func test_selectBucket_largeBucket_stillLeavesAtTenPercent() {
        let areas = [0: 0.40, 1: 0.52] // lead 0.12 ≥ 10% of 0.92
        let counts = [0: 8, 1: 9]
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.25,
                                                   photoCountsByBucket: counts),
            1,
            "normal-sized sticky current still uses the 10% leave bar")
    }

    /// Must-visit entry into a small middle is unchanged — stickiness is leave-only.
    func test_selectBucket_mustVisit_stillStepsIntoSmallMiddleBucket() {
        let areas = [0: 0.10, 1: 0.25, 2: 0.55]
        let counts = [0: 10, 1: 2, 2: 12]
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.25,
                                                   photoCountsByBucket: counts),
            1,
            "must-visit must still land on a 1–2 photo middle before the elevated leave bar applies")
    }

    /// Sub-threshold near-tie between A and small B still keeps A (anti-flicker preserved).
    func test_selectBucket_smallMiddle_subThresholdLeadKeepsCurrent() {
        let areas = [0: 0.30, 1: 0.35, 2: 0.25] // lead 0.05 < 10% of 0.90
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.25),
            0,
            "adjacent small middle with sub-10% lead must not flicker")
    }

    /// Small middle that clearly leads (≥10%) must light — one-row bar must not block it.
    func test_selectBucket_smallMiddle_tenPercentLeadSwitchesDespiteLargeRowBar() {
        let areas = [0: 0.28, 1: 0.40, 2: 0.20] // lead 0.12 ≥ 10% of 0.88 ≈ 0.088
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.25),
            1,
            "1–3 photo middle clearing 10% must light even when one-row bar is larger")
    }

    func test_selectBucket_tieForLead_prefersCurrent() {
        let areas = [0: 0.40, 1: 0.40]
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 1,
                                                   rowEquivalentArea: 0.10),
            1)
    }

    func test_selectBucket_currentLeftViewport_takesAbsoluteBest() {
        let areas = [1: 0.60, 2: 0.20] // bucket 0 gone
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.15),
            1)
    }

    // MARK: - Row-equivalent helper

    func test_rowEquivalentArea_isRowHeightOverViewport() {
        XCTAssertEqual(
            StreamBucketAreaDominance.rowEquivalentArea(viewportHeight: 800, rowHeight: 200),
            0.25,
            accuracy: 1e-12)
        XCTAssertEqual(
            StreamBucketAreaDominance.rowEquivalentArea(viewportHeight: 400, rowHeight: 500),
            1.0,
            accuracy: 1e-12,
            "a row taller than the viewport still caps at one full viewport")
    }
}
