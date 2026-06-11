import XCTest
import RecognitionKit
@testable import TestBenchRunner

/// Pins the TIER-AWARE threshold sweep (review finding 15): at every swept threshold t the sweep
/// must replicate the production matcher — a capture class counts only when its best cosine clears
/// its OWN effective bar at base t (occluded max(t, 0.55), corrected max(t, 0.50)), and the person
/// with the best QUALIFYING score wins. The flat legacy rule (`bestScore >= t`) survives only as the
/// fallback for faces without tier statistics.
final class ThresholdSweepTierTests: XCTestCase {

    // MARK: - Helpers

    private func face(tiers: [PersonTierScores]?,
                      bestScore: Double,
                      bestPerson: String?,
                      expectedDecision: String,
                      expectedPerson: String? = nil) -> SweepFace {
        SweepFace(testCase: 1, index: 0,
                  bestScore: bestScore, bestPerson: bestPerson, tierScores: tiers,
                  expectedDecision: expectedDecision, expectedPerson: expectedPerson)
    }

    private func row(_ report: SweepReport, at t: Double) -> SweepRow {
        guard let r = report.rows.first(where: { abs($0.threshold - t) < 1e-9 }) else {
            XCTFail("no sweep row at threshold \(t)")
            return report.rows[0]
        }
        return r
    }

    // MARK: - Tier-aware classification

    func test_subBarOccludedCapture_doesNotSteerSweepWinner() {
        // The finding-6 scenario as the sweep sees it. Person A: occluded best 0.54 (below its 0.55
        // bar) + bare 0.41; person B: bare 0.50. GT says this face is B. At t = 0.40 the production
        // matcher picks B (qualifying 0.50 beats A's qualifying 0.41; A's raw 0.54 is sub-bar) — a
        // TP. The old flat rule (bestScore 0.54, bestPerson "A") would have called this a FN.
        let tiers = [
            PersonTierScores(name: "A", bests: Matcher.ClassBests(bare: 0.41, occluded: 0.54)),
            PersonTierScores(name: "B", bests: Matcher.ClassBests(bare: 0.50)),
        ]
        let f = face(tiers: tiers, bestScore: 0.54, bestPerson: "A",
                     expectedDecision: "recognised", expectedPerson: "B")
        let report = ThresholdSweep.run(faces: [f], path: "postshutter")

        XCTAssertEqual(row(report, at: 0.40).tp, 1,
                       "B wins by qualifying score at t=0.40 — the flat rule would have crowned A (FN)")
        // At t = 0.52: B's 0.50 is under t, A's bare 0.41 is under t, A's occluded 0.54 is under its
        // 0.55 bar — nobody qualifies, the face is a (recall) miss.
        XCTAssertEqual(row(report, at: 0.52).fn, 1, "nobody qualifies at t=0.52")
        XCTAssertTrue(report.tierFlaggedCapturesPresent,
                      "an occluded class best is present — the report must surface it")
        XCTAssertEqual(report.tierDecidedFaceCount, 1)
    }

    func test_strangerWithSubBarOccludedScore_isTrueNegative_notFalsePositive() {
        // A stranger whose best hit is an occluded capture at 0.50: above the base 0.40 but below the
        // 0.55 occluded bar. The shipped matcher rejects it, so the sweep must score a TN at t=0.40.
        // The flat rule would have counted an FP and misreported precision — exactly the
        // miscalibration finding 15 is about (the 0.55 dial could never validate).
        let tiers = [PersonTierScores(name: "A", bests: Matcher.ClassBests(occluded: 0.50))]
        let f = face(tiers: tiers, bestScore: 0.50, bestPerson: "A", expectedDecision: "stranger")
        let report = ThresholdSweep.run(faces: [f], path: "postshutter")

        XCTAssertEqual(row(report, at: 0.40).tn, 1, "sub-bar occluded stranger is a TN, not an FP")
        XCTAssertEqual(row(report, at: 0.40).fp, 0)
        XCTAssertEqual(row(report, at: 0.30).fp, 0, "the occluded bar holds at every base threshold")
    }

    func test_occludedBarIsMaxOfBaseAndOccludedThreshold() {
        // A genuine occluded match at 0.60 clears max(t, 0.55) for t <= 0.60 (inclusive at 0.60) and
        // fails above — the bar must track max(t, occludedThreshold), not a constant 0.55.
        let tiers = [PersonTierScores(name: "A", bests: Matcher.ClassBests(occluded: 0.60))]
        let f = face(tiers: tiers, bestScore: 0.60, bestPerson: "A",
                     expectedDecision: "recognised", expectedPerson: "A")
        let report = ThresholdSweep.run(faces: [f], path: "postshutter")

        XCTAssertEqual(row(report, at: 0.40).tp, 1, "0.60 clears max(0.40, 0.55)")
        XCTAssertEqual(row(report, at: 0.60).tp, 1, "0.60 clears max(0.60, 0.55) inclusively")
        XCTAssertEqual(row(report, at: 0.65).fn, 1, "0.60 fails max(0.65, 0.55)")
    }

    func test_correctedCaptureHeldToCorrectedBar() {
        // A corrected-class best at 0.45: above base 0.40 but below the 0.50 corrected bar — not a
        // match at t=0.40 (FN for a GT-recognised face), matching the shipped §4.7 behaviour.
        let tiers = [PersonTierScores(name: "A", bests: Matcher.ClassBests(corrected: 0.45))]
        let f = face(tiers: tiers, bestScore: 0.45, bestPerson: "A",
                     expectedDecision: "recognised", expectedPerson: "A")
        let report = ThresholdSweep.run(faces: [f], path: "postshutter")

        XCTAssertEqual(row(report, at: 0.40).fn, 1, "0.45 corrected is under its 0.50 bar")
        XCTAssertTrue(report.tierFlaggedCapturesPresent)
    }

    // MARK: - Fallback + reporting

    func test_legacyFaceWithoutTierStats_usesFlatRule() {
        // Embed-failed faces and pre-telemetry sidecars carry no tier statistics: the sweep falls
        // back to the flat bestScore >= t rule (identical to production for an all-bare roster).
        let f = face(tiers: nil, bestScore: 0.50, bestPerson: "A",
                     expectedDecision: "recognised", expectedPerson: "A")
        let report = ThresholdSweep.run(faces: [f], path: "postshutter")

        XCTAssertEqual(row(report, at: 0.40).tp, 1)
        XCTAssertEqual(row(report, at: 0.52).fn, 1)
        XCTAssertEqual(report.tierDecidedFaceCount, 0)
        XCTAssertFalse(report.tierFlaggedCapturesPresent)
    }

    func test_allBareTierStats_matchFlatRule_andReportNoTierFlags() {
        // With only bare class bests the production rule degenerates to bestScore >= t: tier-aware
        // and flat classification must agree row-for-row, and the report must say no tier flags.
        let tiers = [PersonTierScores(name: "A", bests: Matcher.ClassBests(bare: 0.47))]
        let tiered = face(tiers: tiers, bestScore: 0.47, bestPerson: "A",
                          expectedDecision: "recognised", expectedPerson: "A")
        let flat = face(tiers: nil, bestScore: 0.47, bestPerson: "A",
                        expectedDecision: "recognised", expectedPerson: "A")
        let tieredReport = ThresholdSweep.run(faces: [tiered], path: "postshutter")
        let flatReport = ThresholdSweep.run(faces: [flat], path: "postshutter")

        for (a, b) in zip(tieredReport.rows, flatReport.rows) {
            XCTAssertEqual(a.tp, b.tp, "bare-only tier stats must reproduce the flat rule at t=\(a.threshold)")
            XCTAssertEqual(a.fn, b.fn)
        }
        XCTAssertFalse(tieredReport.tierFlaggedCapturesPresent)
        XCTAssertEqual(tieredReport.tierDecidedFaceCount, 1)
    }

    func test_tierNote_namesTheRuleUsed() {
        // The sweep output must say whether the production bars were in play (finding 15: the old
        // output silently claimed matcher fidelity it did not have).
        let occluded = ThresholdSweep.run(
            faces: [face(tiers: [PersonTierScores(name: "A", bests: Matcher.ClassBests(occluded: 0.5))],
                         bestScore: 0.5, bestPerson: "A", expectedDecision: "stranger")],
            path: "postshutter")
        XCTAssertTrue(ThresholdSweep.tierNote(occluded).contains("Tier-flagged captures present"))

        let legacy = ThresholdSweep.run(
            faces: [face(tiers: nil, bestScore: 0.5, bestPerson: "A", expectedDecision: "stranger")],
            path: "postshutter")
        XCTAssertTrue(ThresholdSweep.tierNote(legacy).contains("No tier statistics recorded"))
    }
}
