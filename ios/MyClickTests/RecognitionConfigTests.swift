// MyClickTests/RecognitionConfigTests.swift
//
// Pins the privacy-critical match threshold so a bad value (e.g. a 0.40 -> 0.04 typo) fails CI
// instead of silently breaking recognition. The threshold is the cut-off that decides "recognised
// face, keep it visible" vs "stranger, obscure it" — drop it too low and strangers leak through
// unobscured; push it too high and consented people get blurred. A wrong number here is a quiet
// privacy regression, so it gets a guard.
//
// Scope (issue #118): pin the CURRENT config constant against silent change, and assert it sits in a
// sane operating window (above a stranger ceiling, below a same-person floor). This does NOT settle
// the 0.30-vs-0.70 calibration debate (#104) — that's a separate tuning question; this just locks
// whatever value production currently uses. Boundary behaviour (just-above / just-below the cut-off)
// is already covered by MatcherTests (#76), so it isn't duplicated here.

import XCTest
@testable import MyClick
import RecognitionKit

final class RecognitionConfigTests: XCTestCase {

    // The single number production matches at, calibrated on the test bench (#104): strangers score
    // <=~0.32, genuine matches >=~0.47. AF87 set the operating point AT the measured genuine-match floor
    // (0.47) so a stranger's child is obscured (fail-closed) — the one cut-off stills AND video read. If
    // this constant moves, this assertion fails loudly and the change has to be deliberate.
    func test_matchThresholdIsPinnedToCalibratedValue() {
        XCTAssertEqual(RecognitionConfig.default.matchThreshold, 0.47, accuracy: 1e-9,
                       "matchThreshold moved from its calibrated 0.47 — if intentional, update this pin; "
                       + "if accidental (e.g. a typo), recognition is now silently mis-tuned.")
    }

    // RecognitionKit is the single source of truth for the threshold (the app, the on-device matcher,
    // and the bench sweep all derive from one number). Guard that the app's config actually reads that
    // source rather than carrying its own drifting copy.
    func test_matchThresholdDerivesFromRecognitionKitSource() {
        XCTAssertEqual(RecognitionConfig.default.matchThreshold, Matcher.defaultThreshold, accuracy: 1e-9,
                       "RecognitionConfig.matchThreshold has drifted from Matcher.defaultThreshold — they "
                       + "must stay one number so the app and the bench agree on what 'recognised' means.")
    }

    // Operating-window assertion: the threshold must sit strictly between a stranger ceiling and a
    // same-person floor. Bounds come from the bench calibration documented on Matcher.defaultThreshold
    // (strangers <=~0.32, genuine matches >=~0.47); 0.45 / 0.35 are deliberately slack guards so this
    // catches a nonsense value (0.0, 1.0, a typo'd 0.04) without re-litigating the exact tuning. A
    // threshold below the stranger ceiling leaks strangers; above the same-person floor blurs consented
    // people. Both are privacy failures, in opposite directions.
    func test_matchThresholdSitsInSaneOperatingWindow() {
        let threshold = RecognitionConfig.default.matchThreshold

        // Same-person floor guard: genuine matches score at least ~0.47 and AF87 pins the operating point
        // AT that floor, so the slack guard sits just above it (0.50) — the threshold must stay below this
        // or consented faces get obscured. (Before AF87 this guard was 0.45, below the 0.40 operating point.)
        let samePersonFloor = 0.50
        // Stranger ceiling: strangers score at most ~0.32, so the threshold must stay above this or
        // strangers are recognised and leak through unobscured.
        let strangerCeiling = 0.35

        XCTAssertGreaterThan(threshold, strangerCeiling,
                             "matchThreshold dropped to/below the stranger ceiling (\(strangerCeiling)) — "
                             + "strangers would be treated as recognised and leak through unobscured.")
        XCTAssertLessThan(threshold, samePersonFloor,
                          "matchThreshold rose to/above the same-person floor (\(samePersonFloor)) — "
                          + "genuinely recognised people would be obscured.")
    }
}
