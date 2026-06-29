import XCTest
import SwiftUI
@testable import MyClick

/// Slice D — the black-to-blue RELATIVE colour ramp (§2.2–§2.3) and the average-per-bucket aggregation
/// (§2.4). Pure math + colour, no SwiftUI view needed (only `Color` resolution).
final class ViewTimeHeatmapTests: XCTestCase {

    // MARK: Relative scaling (§2.3 — the user's own most-viewed photo = full intensity)

    func test_neverViewed_isZeroIntensity() {
        XCTAssertEqual(ViewTimeHeatmap.intensity(value: 0, peak: 100), 0, "a never-viewed photo is black")
    }

    func test_peakPhoto_isFullIntensity() {
        XCTAssertEqual(ViewTimeHeatmap.intensity(value: 42, peak: 42), 1.0, accuracy: 1e-9,
                       "the stream's most-viewed photo maps to full blue")
    }

    func test_relativeScale_isRatioToPeak_notAbsolute() {
        // No absolute constant: the SAME value reads differently depending on the stream's own peak.
        XCTAssertEqual(ViewTimeHeatmap.intensity(value: 5, peak: 10), 0.5, accuracy: 1e-9)
        XCTAssertEqual(ViewTimeHeatmap.intensity(value: 5, peak: 100), 0.05, accuracy: 1e-9,
                       "5s is half-bright in a 10s-peak stream but dim in a 100s-peak stream — relative, not absolute")
    }

    func test_zeroPeak_allBlack() {
        // Nobody has viewed anything yet — every photo is black (peak 0).
        XCTAssertEqual(ViewTimeHeatmap.intensity(value: 0, peak: 0), 0)
        XCTAssertEqual(ViewTimeHeatmap.intensity(value: 3, peak: 0), 0,
                       "a non-positive peak yields 0 for every photo")
    }

    func test_intensity_clampsAbovePeak() {
        // Defensive: a value above the supplied peak still clamps to full, never beyond.
        XCTAssertEqual(ViewTimeHeatmap.intensity(value: 12, peak: 10), 1.0, accuracy: 1e-9)
    }

    // MARK: The black-to-blue ramp (§2.2 — single hue, black at 0, bright blue at peak)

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

    // MARK: Bucket averaging (§2.4 — a zoomed-out row projects the AVERAGE, not sum or max)

    func test_bucketAverage_isTheMean() {
        XCTAssertEqual(ViewTimeHeatmap.bucketAverage([10, 0, 0, 0]), 2.5, accuracy: 1e-9)
    }

    func test_bucketAverage_oneHotPhotoReadsDim_notBright() {
        // A row of mostly-unseen photos with one heavily-viewed one must read DIM (average), not bright (sum/max).
        let oneHot = ViewTimeHeatmap.bucketAverage([100, 0, 0, 0, 0, 0, 0, 0, 0, 0])   // average 10
        let allModerate = ViewTimeHeatmap.bucketAverage(Array(repeating: 50.0, count: 10))   // average 50
        XCTAssertLessThan(oneHot, allModerate,
                          "averaging keeps a single hot photo from lighting up a mostly-unseen bucket")
        // Sanity: a sum or max would have inverted this (sum 100 vs 500, max 100 vs 50).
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
