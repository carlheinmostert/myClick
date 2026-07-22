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
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.50),
            0,
            "when rowEquivalent is the LARGER threshold and lead is below it, keep current")
        XCTAssertEqual(
            StreamBucketAreaDominance.selectBucket(areasByBucket: areas,
                                                   currentBucketIndex: 0,
                                                   rowEquivalentArea: 0.05),
            1,
            "lead 0.12 ≥ 10% of total unlocks the switch even if rowEquivalent is tiny")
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
