import XCTest
@testable import MyClick

/// Heart Slice A — the pure heart logic (`StreamHeart`): the effective-hearted tri-state rule and the
/// bottom-to-top dark-red fill fraction clamp, plus the unified keep-threshold dial. No SwiftUI host, no store.
final class StreamHeartTests: XCTestCase {

    private var keep: Double { StreamSettings.keepThresholdSeconds }

    // MARK: effectiveHearted = favourite ?? (viewTimeSeconds >= keepThresholdSeconds)

    func test_effectiveHearted_manualTrueWins_evenWithZeroViewTime() {
        XCTAssertTrue(StreamHeart.effectiveHearted(favourite: true, viewTimeSeconds: 0),
                      "an explicit heart wins regardless of ViewTime")
    }

    func test_effectiveHearted_manualFalseOverridesAutoFull() {
        XCTAssertFalse(StreamHeart.effectiveHearted(favourite: false, viewTimeSeconds: keep + 100),
                       "an explicit un-heart overrides an auto-full dwell")
    }

    func test_effectiveHearted_autoFullCountsWhenNoChoice() {
        XCTAssertTrue(StreamHeart.effectiveHearted(favourite: nil, viewTimeSeconds: keep),
                      "at the keep threshold with no choice ⇒ auto-hearted")
        XCTAssertTrue(StreamHeart.effectiveHearted(favourite: nil, viewTimeSeconds: keep + 1),
                      "over the keep threshold with no choice ⇒ auto-hearted")
    }

    func test_effectiveHearted_belowThresholdWithNoChoiceIsNotHearted() {
        XCTAssertFalse(StreamHeart.effectiveHearted(favourite: nil, viewTimeSeconds: 0),
                       "never-viewed + no choice ⇒ not hearted")
        XCTAssertFalse(StreamHeart.effectiveHearted(favourite: nil, viewTimeSeconds: keep - 0.01),
                       "just below the keep threshold + no choice ⇒ not hearted")
    }

    // MARK: fillFraction = clamp(viewTimeSeconds / keepThresholdSeconds, 0, 1)

    func test_fillFraction_zeroAndNegativeAreEmpty() {
        XCTAssertEqual(StreamHeart.fillFraction(viewTimeSeconds: 0), 0, accuracy: 1e-12)
        XCTAssertEqual(StreamHeart.fillFraction(viewTimeSeconds: -5), 0, accuracy: 1e-12,
                       "a negative never reads below 0")
    }

    func test_fillFraction_isLinearToTheThreshold() {
        XCTAssertEqual(StreamHeart.fillFraction(viewTimeSeconds: keep * 0.25), 0.25, accuracy: 1e-12)
        XCTAssertEqual(StreamHeart.fillFraction(viewTimeSeconds: keep * 0.5), 0.5, accuracy: 1e-12)
        XCTAssertEqual(StreamHeart.fillFraction(viewTimeSeconds: keep * 0.75), 0.75, accuracy: 1e-12)
    }

    func test_fillFraction_brimsAtThresholdAndClampsAbove() {
        XCTAssertEqual(StreamHeart.fillFraction(viewTimeSeconds: keep), 1, accuracy: 1e-12,
                       "the heart brims exactly at the keep threshold")
        XCTAssertEqual(StreamHeart.fillFraction(viewTimeSeconds: keep * 10), 1, accuracy: 1e-12,
                       "the fill clamps to 1 above the threshold (never >1)")
    }

    // MARK: the unified dial

    func test_keepThresholdIsTheSameDialTheHeatmapSaturatesAt() {
        XCTAssertEqual(StreamSettings.keepThresholdSeconds, ViewTimeHeatmap.fullyHotSeconds,
                       "heart-full == fully-hot == keep threshold is ONE number")
    }
}
