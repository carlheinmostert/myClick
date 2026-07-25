import XCTest
import SwiftUI
@testable import MyClick

/// Slice D — the black-to-RED ATTENTION ramp, PURE-ABSOLUTE saturating curve (single configurable hot hue)
/// + the average-SECONDS-per-bucket aggregation. The tuner's locked model: a photo's colour depends ONLY on
/// its own seconds (no relative `value/peak` re-normalisation). Pure math + colour, no SwiftUI view needed.
///
/// Tuner values: hotColour = RED, fullyHotSeconds = StreamSettings.keepThresholdSeconds (unified with the heart
/// keep threshold, Heart Slice A — READ the dial, never restate its value here: this line said "default 30"
/// through both K35's 15s and ccf1d44f's 10s), tau = fullyHotSeconds / 2.303, gamma = 2.45, floor = 0.23.
/// Model:
///   intensity(s) = (s<=0) ? 0 : 1 - exp(-s/tau)
///   lift(s)      = floor + (1-floor)*pow(intensity, gamma)   // 0 for s<=0
///   rgb          = hotColour * lift
final class ViewTimeHeatmapTests: XCTestCase {

    // MARK: Pure-absolute saturating curve (a photo's brightness tracks its OWN seconds, ignores any peak)

    func test_neverViewed_isZeroIntensity() {
        XCTAssertEqual(ViewTimeHeatmap.intensity(value: 0), 0, "a never-viewed photo is black")
    }

    func test_intensity_isPureAbsolute_ignoresPeak() {
        // The colour model is pure-absolute: the same seconds give the same intensity regardless of `peak`.
        let a = ViewTimeHeatmap.intensity(value: 12, peak: 12)
        let b = ViewTimeHeatmap.intensity(value: 12, peak: 1000)
        let c = ViewTimeHeatmap.intensity(value: 12, peak: 0)
        XCTAssertEqual(a, b, accuracy: 1e-12, "intensity does not depend on the stream peak")
        XCTAssertEqual(a, c, accuracy: 1e-12, "intensity does not depend on the stream peak")
    }

    func test_intensity_matchesTunerFormula() {
        // 1 - exp(-s/tau), tau = fullyHotSeconds/2.303. `fullyHotSeconds` is now UNIFIED with the heart keep
        // threshold (Heart Slice A) — derive tau from the live constant so the assertion tracks the dial.
        let tau = StreamSettings.keepThresholdSeconds / 2.303
        for s in [2.0, 5.0, 20.0, 29.0, 60.0] {
            XCTAssertEqual(ViewTimeHeatmap.intensity(value: s), 1 - exp(-s / tau), accuracy: 1e-9,
                           "intensity matches the absolute saturating formula (s=\(s))")
        }
    }

    func test_fullyHotSeconds_isUnifiedWithKeepThreshold() {
        // Heart Slice A — "fully hot" == "heart full" == the keep threshold is ONE number.
        XCTAssertEqual(ViewTimeHeatmap.fullyHotSeconds, StreamSettings.keepThresholdSeconds,
                       "the heatmap saturation point reads the unified keep-threshold dial")
    }

    func test_intensityAtFullyHotSeconds_isNearNinetyPercent() {
        // tau is derived so intensity(fullyHotSeconds) ≈ 1 - exp(-2.303) ≈ 0.9 at WHATEVER the dial is set to.
        let i = ViewTimeHeatmap.intensity(value: ViewTimeHeatmap.fullyHotSeconds)
        XCTAssertEqual(i, 0.9, accuracy: 0.01, "the fully-hot anchor reads ~0.9 intensity at the dial")
    }

    func test_intensity_clampsTowardOne() {
        let i = ViewTimeHeatmap.intensity(value: 100_000)
        XCTAssertLessThanOrEqual(i, 1.0)
        XCTAssertGreaterThan(i, 0.99, "a huge dwell saturates near full")
    }

    func test_brightnessIsMonotonicInSeconds() {
        var last = -1.0
        for s in stride(from: 0.0, through: 60.0, by: 2.0) {
            let l = ViewTimeHeatmap.lift(value: s)
            XCTAssertGreaterThanOrEqual(l, last, "lift rises with seconds (s=\(s))")
            last = l
        }
    }

    // MARK: The lift (floor + gamma) — the tuner's exact expected anchors

    func test_lift_neverViewed_isZero_noFloorPedestal() {
        XCTAssertEqual(ViewTimeHeatmap.lift(value: 0), 0, "0 seconds stays pure black — the floor never lifts it")
    }

    func test_lift_aTenthOfThreshold_darkRedNearFloor() {
        // A brief glance — a TENTH of the way to a keep — sits just above the floor: a DARK red.
        // Anchored to the live dial rather than a pinned 2s, because the lift at a fixed FRACTION of the threshold
        // is dial-INVARIANT: intensity(fullyHotSeconds*f) = 1-exp(-2.303*f), so the dial CANCELS and ~0.24 is a
        // constant of the curve's SHAPE, not a coincidence of one threshold value. At f=1/10: intensity ~0.206,
        // shaped tiny (~0.021), lift ~0.246 — just above the floor.
        // (The old test pinned value:2, authored against a 30s threshold. K35's 15s left it scraping through by
        //  0.0004 — 0.2596 against a 0.26 bound — and ccf1d44f's 10s finally broke it: a FIXED 2s is an ever-larger
        //  share of a shrinking threshold, so an absolute anchor here can only ever drift. The fraction can't.)
        let glance = ViewTimeHeatmap.fullyHotSeconds / 10
        let l = ViewTimeHeatmap.lift(value: glance)
        XCTAssertEqual(l, 0.24, accuracy: 0.02, "a brief glance sits just above the floor (~0.24): dark red")
        XCTAssertGreaterThan(l, ViewTimeHeatmap.floor, "a real (if brief) view is at least the floor")
    }

    func test_lift_twoThirdsOfThreshold_midRed() {
        // A dwell at TWO-THIRDS of the keep threshold reads mid red (~0.67). Anchored to the live dial
        // (Heart Slice A unified `fullyHotSeconds`) rather than a pinned 20s, because the dial is dial-
        // invariant at a fixed FRACTION of the threshold: intensity(fullyHotSeconds*f) = 1-exp(-2.303*f),
        // independent of the dial value. At f=2/3: intensity ~0.785, shaped ~0.552, lift ~0.66 — mid red.
        // (The old test pinned value:20 when the threshold was ~29-30s; K35 halved the threshold to 15s,
        // so a fixed 20s is now PAST fully-hot and reads bright red — the anchor must track the dial.)
        let midDwell = ViewTimeHeatmap.fullyHotSeconds * (2.0 / 3.0)
        let l = ViewTimeHeatmap.lift(value: midDwell)
        XCTAssertEqual(l, 0.67, accuracy: 0.03, "a two-thirds-of-threshold dwell reads mid red (~0.67)")
    }

    func test_lift_atFullyHotSeconds_brightRed() {
        // At fullyHotSeconds (the unified keep threshold, Heart Slice A): intensity ~0.900, shaped ~0.773,
        // lift ~0.82 — bright red. Read the dial so the anchor tracks it (was pinned at 29; now 30).
        let l = ViewTimeHeatmap.lift(value: ViewTimeHeatmap.fullyHotSeconds)
        XCTAssertEqual(l, 0.82, accuracy: 0.03, "a full dwell at the keep threshold reads bright red (~0.82)")
    }

    func test_gamma_keepsLowSecondsDark_highContrast() {
        // gamma 2.45 steepens the low end: a brief view stays much darker than a real dwell (high contrast).
        let glance = ViewTimeHeatmap.lift(value: 2)
        let dwell = ViewTimeHeatmap.lift(value: 20)
        XCTAssertGreaterThan(dwell, glance + 0.35, "a real dwell is far brighter than a glance (gamma contrast)")
    }

    // MARK: The black-to-RED ramp (single hot hue, black at 0, bright red at full)

    func test_zeroSeconds_isPureBlack() {
        let (r, g, b) = rgb(ViewTimeHeatmap.color(value: 0))
        XCTAssertEqual(r, 0, accuracy: 1e-6)
        XCTAssertEqual(g, 0, accuracy: 1e-6)
        XCTAssertEqual(b, 0, accuracy: 1e-6, "never-viewed renders pure black")
    }

    func test_rampIsRed_redDominates_greenBlueZero() {
        // The hot hue is RED: as seconds rise, RED rises and green/blue stay ~0 (no hue drift).
        var lastR: CGFloat = -1
        for s in stride(from: 0.0, through: 40.0, by: 4.0) {
            let (r, g, b) = rgb(ViewTimeHeatmap.color(value: s))
            XCTAssertGreaterThanOrEqual(r, lastR, "red rises monotonically with ViewTime (s=\(s))")
            lastR = r
            XCTAssertEqual(g, 0, accuracy: 1e-6, "green stays 0 — pure red hue (s=\(s))")
            XCTAssertEqual(b, 0, accuracy: 1e-6, "blue stays 0 — pure red hue (s=\(s))")
        }
    }

    func test_redChannelEqualsLift() {
        // rgb = hotColour * lift, and hotColour.r == 1, so the red channel IS the lift.
        for s in [2.0, 20.0, 29.0] {
            let (r, _, _) = rgb(ViewTimeHeatmap.color(value: s))
            XCTAssertEqual(Double(r), ViewTimeHeatmap.lift(value: s), accuracy: 1e-5,
                           "the red channel equals the lift (hotColour.r == 1), s=\(s)")
        }
    }

    func test_peakIsBrighterThanMidtone() {
        let (midR, _, _) = rgb(ViewTimeHeatmap.color(value: 8))
        let (fullR, _, _) = rgb(ViewTimeHeatmap.color(value: 40))
        XCTAssertGreaterThan(fullR, midR, "a long dwell is a brighter red than a short one")
    }

    // MARK: Glow — derived from hotColour (a lightened RED), threshold ~0.4

    func test_glow_strongMarkGlowsRed() {
        // A strongly-viewed mark glows in the hot hue (RED-biased), not blue.
        let c = ViewTimeHeatmap.glow(value: 29)
        let (r, g, b) = rgb(c)
        XCTAssertGreaterThan(r, g, "the glow is red-biased (red > green)")
        XCTAssertGreaterThan(r, b, "the glow is red-biased (red > blue)")
    }

    func test_glow_briefViewBelowThresholdIsClear() {
        // A brief view (lift below the ~0.4 threshold) has no glow.
        let c = ViewTimeHeatmap.glow(value: 2)
        let (r, g, b, a) = rgba(c)
        XCTAssertEqual(a, 0, accuracy: 1e-6, "below the glow threshold there is no halo")
        _ = (r, g, b)
    }

    // MARK: Bucket averaging — AVERAGE SECONDS, then the curve (§2.4, zoom coherence)

    func test_bucketAverage_isTheMeanOfSeconds() {
        // [20s, 0s, 0s, 0s] reads like ~5s (the average seconds), NOT like 20s (sum/max).
        XCTAssertEqual(ViewTimeHeatmap.bucketAverage([20, 0, 0, 0]), 5, accuracy: 1e-9,
                       "a bucket projects its AVERAGE seconds")
    }

    func test_bucketAverage_oneHotPhotoReadsDim_notBright() {
        // A row of mostly-unseen photos with one heavily-viewed one must read DIM (average seconds), not bright.
        let oneHot = ViewTimeHeatmap.bucketAverage([100, 0, 0, 0, 0, 0, 0, 0, 0, 0])   // average 10s
        let allModerate = ViewTimeHeatmap.bucketAverage(Array(repeating: 50.0, count: 10))   // average 50s
        XCTAssertLessThan(oneHot, allModerate,
                          "averaging keeps a single hot photo from lighting up a mostly-unseen bucket")
        // And once curved (pure absolute): the dim bucket's lift is below the moderate bucket's.
        XCTAssertLessThan(ViewTimeHeatmap.lift(value: oneHot), ViewTimeHeatmap.lift(value: allModerate),
                          "the curve preserves the dim-vs-bright ordering of the averages")
    }

    func test_bucketAverage_emptyIsZero() {
        XCTAssertEqual(ViewTimeHeatmap.bucketAverage([]), 0)
    }

    // MARK: Bucket MAX — the SPINE-MARK colour now uses the hottest member (build 1023)

    func test_bucketMax_isTheHottestMembersSeconds() {
        // A 2-min bucket holding ONE heavily-viewed 44s photo (and 19 unseen) projects 44s — the hottest member
        // — NOT the ~2s average. So the bucket glows full red instead of near-black.
        var bucket = Array(repeating: 0.0, count: 19)
        bucket.insert(44, at: 7)
        XCTAssertEqual(ViewTimeHeatmap.bucketMax(bucket), 44, accuracy: 1e-9,
                       "a bucket projects its HOTTEST member's seconds for the mark colour")
    }

    func test_bucketMax_oneHotPhotoGlowsFullRed_notWashedOut() {
        // The whole point of MAX over average: a single hot photo lights the bucket. The MAX seconds curve to a
        // far brighter lift than the AVERAGE would.
        let bucket = [44.0, 0, 0, 0, 0, 0, 0, 0, 0, 0]   // average 4.4s, max 44s
        let maxLift = ViewTimeHeatmap.lift(value: ViewTimeHeatmap.bucketMax(bucket))
        let avgLift = ViewTimeHeatmap.lift(value: ViewTimeHeatmap.bucketAverage(bucket))
        XCTAssertGreaterThan(maxLift, avgLift + 0.3,
                             "the hottest-member bucket glows far brighter than the averaged one (no wash-out)")
        // And the MAX bucket reads near a full dwell (44s is well past `fullyHotSeconds` at any dial value this
        // ships with — the line used to say "29"), i.e. bright red.
        XCTAssertGreaterThan(maxLift, 0.8, "a 44s hottest member reads bright red")
    }

    func test_bucketMax_emptyIsZero() {
        XCTAssertEqual(ViewTimeHeatmap.bucketMax([]), 0, "an empty bucket projects 0 (black)")
    }

    func test_bucketMax_allZeroStaysBlack() {
        // A bucket of all-unseen photos stays black (max 0).
        XCTAssertEqual(ViewTimeHeatmap.bucketMax([0, 0, 0, 0]), 0, accuracy: 1e-9)
        XCTAssertEqual(ViewTimeHeatmap.lift(value: ViewTimeHeatmap.bucketMax([0, 0, 0, 0])), 0,
                       "an all-unseen bucket stays pure black")
    }

    // MARK: helpers

    private func rgb(_ color: Color) -> (CGFloat, CGFloat, CGFloat) {
        let (r, g, b, _) = rgba(color)
        return (r, g, b)
    }

    private func rgba(_ color: Color) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b, a)
    }
}
