import XCTest
import SwiftUI
@testable import MyClick

/// Slice D — the black-to-blue ATTENTION ramp with the BLENDED absolute-saturating + faint-relative-tilt
/// curve (single hue) and the average-SECONDS-per-bucket aggregation. Pure math + colour, no SwiftUI view
/// needed (only `Color` resolution). Brightness now MEANS real seconds, not "the max of the set".
final class ViewTimeHeatmapTests: XCTestCase {

    // MARK: Absolute saturating curve (a photo's brightness tracks its OWN seconds, not the set's max)

    func test_twentySecondsAlone_readsBright() {
        // A single 20s photo (it IS its own peak) must read bright — real dwell lights up.
        let i = ViewTimeHeatmap.intensity(value: 20, peak: 20)
        XCTAssertGreaterThan(i, 0.75, "a 20s photo alone reads bright (absolute attention), not just 'the max'")
    }

    func test_twoSecondsAlone_readsDim() {
        // A single 2s glance (also its own peak) must stay DIM — a glance is not a dwell, even when it's the max.
        let i = ViewTimeHeatmap.intensity(value: 2, peak: 2)
        XCTAssertLessThan(i, 0.25, "a 2s glance stays dim even though it is the most-viewed of the set")
    }

    func test_twentyVsFive_twentyClearlyBrighter_bothNonTrivial() {
        // 20s and 5s in the same stream (peak 20): the 20s is clearly brighter, both are non-trivial.
        let hot = ViewTimeHeatmap.intensity(value: 20, peak: 20)
        let warm = ViewTimeHeatmap.intensity(value: 5, peak: 20)
        XCTAssertGreaterThan(hot, warm + 0.2, "20s reads clearly brighter than 5s")
        XCTAssertGreaterThan(warm, 0.1, "5s is still a non-trivial mark, not black")
        XCTAssertLessThan(warm, hot, "the two are distinguishable")
    }

    func test_topPhoto_neverDimmedByTilt() {
        // The faint relative tilt must NEVER dim the leader: the peak photo keeps its FULL pure-absolute value.
        for s in [3.0, 8.0, 20.0, 40.0] {
            let blended = ViewTimeHeatmap.intensity(value: s, peak: s)        // leader: value == peak
            let pureAbsolute = 1 - exp(-s / (ViewTimeHeatmap.fullyHotSeconds / 2.303))
            XCTAssertGreaterThanOrEqual(blended, pureAbsolute - 1e-9,
                                        "the tilt never dims the leader (s=\(s))")
            XCTAssertEqual(blended, pureAbsolute, accuracy: 1e-9,
                           "the leader's blended intensity equals its pure absolute value (s=\(s))")
        }
    }

    func test_tilt_nudgesNonLeadersDimmer_butAboveZero() {
        // A non-leader is nudged slightly below its pure-absolute value (the leader edges ahead), but stays > 0.
        let pureAbs5 = 1 - exp(-5 / (ViewTimeHeatmap.fullyHotSeconds / 2.303))
        let blended5 = ViewTimeHeatmap.intensity(value: 5, peak: 20)   // 5s with a 20s leader present
        XCTAssertLessThan(blended5, pureAbs5, "a non-leader is nudged slightly dimmer than its pure absolute")
        XCTAssertGreaterThan(blended5, 0, "but still lit, not black")
    }

    func test_neverViewed_isZeroIntensity() {
        XCTAssertEqual(ViewTimeHeatmap.intensity(value: 0, peak: 100), 0, "a never-viewed photo is black")
    }

    func test_brightnessIsMonotonicInSeconds() {
        // More seconds → more brightness (within one stream, holding peak fixed at the largest sample).
        var last = -1.0
        for s in stride(from: 0.0, through: 60.0, by: 2.0) {
            let i = ViewTimeHeatmap.intensity(value: s, peak: 60)
            XCTAssertGreaterThanOrEqual(i, last, "intensity rises with seconds (s=\(s))")
            last = i
        }
    }

    func test_intensity_clampsToOne() {
        // Defensive: an absurdly long dwell still clamps to full, never beyond.
        let i = ViewTimeHeatmap.intensity(value: 100_000, peak: 100_000)
        XCTAssertLessThanOrEqual(i, 1.0)
        XCTAssertGreaterThan(i, 0.99, "a huge dwell saturates near full")
    }

    func test_zeroPeak_absoluteCurveStillCarries() {
        // A non-positive peak collapses the tilt to neutral; the absolute base still lights real seconds.
        XCTAssertEqual(ViewTimeHeatmap.intensity(value: 0, peak: 0), 0, "0s is still black")
        let i = ViewTimeHeatmap.intensity(value: 20, peak: 0)
        XCTAssertGreaterThan(i, 0.75, "with no relative info, 20s still reads bright off the absolute curve")
    }

    // MARK: The black-to-blue ramp (single hue, black at 0, bright blue at full)

    func test_zeroIntensity_isPureBlack() {
        let c = ViewTimeHeatmap.color(intensity: 0)
        let (r, g, b) = rgb(c)
        XCTAssertEqual(r, 0, accuracy: 1e-6)
        XCTAssertEqual(g, 0, accuracy: 1e-6)
        XCTAssertEqual(b, 0, accuracy: 1e-6, "never-viewed renders pure black")
    }

    func test_rampIsMonotonicInBlue_andStaysBlue() {
        // As intensity rises the blue channel rises monotonically and stays the dominant channel (single hue).
        var lastB: CGFloat = -1
        for step in stride(from: 0.0, through: 1.0, by: 0.1) {
            let (r, g, b) = rgb(ViewTimeHeatmap.color(intensity: step))
            XCTAssertGreaterThanOrEqual(b, lastB, "blue rises monotonically with ViewTime")
            lastB = b
            if step > 0 {
                XCTAssertGreaterThan(b, r, "blue dominates red (the hue stays blue, never drifts warm)")
                XCTAssertGreaterThanOrEqual(b, g, "blue dominates green (single blue hue)")
            }
        }
    }

    func test_peakIsBrighterThanMidtone() {
        let (_, _, midB) = rgb(ViewTimeHeatmap.color(intensity: 0.5))
        let (_, _, fullB) = rgb(ViewTimeHeatmap.color(intensity: 1.0))
        XCTAssertGreaterThan(fullB, midB, "the most-viewed photo is the brightest blue on the strip")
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
        // And once curved: the dim bucket's intensity is below the moderate bucket's.
        let dim = ViewTimeHeatmap.intensity(value: oneHot, peak: allModerate)
        let bright = ViewTimeHeatmap.intensity(value: allModerate, peak: allModerate)
        XCTAssertLessThan(dim, bright, "the curve preserves the dim-vs-bright ordering of the averages")
    }

    func test_bucketAverage_emptyIsZero() {
        XCTAssertEqual(ViewTimeHeatmap.bucketAverage([]), 0)
    }

    // MARK: helpers

    private func rgb(_ color: Color) -> (CGFloat, CGFloat, CGFloat) {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b)
    }
}
