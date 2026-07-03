import XCTest
@testable import MyClick

/// Item 6 — the pure continuous-zoom ⇄ friendly-unit-ladder math. No SwiftUI, no gesture, no clock: these
/// exercise `BucketLadder` (the single source-of-truth ladder + labels) and `StreamZoomScale` (the continuous
/// scale → rung selection, the clamping, and the live pinch step).
final class StreamZoomLadderTests: XCTestCase {

    private let defaultGain: CGFloat = 2.0

    override func setUpWithError() throws {
        StreamZoomScale.cumulativeGain = defaultGain
    }

    override func tearDownWithError() throws {
        StreamZoomScale.cumulativeGain = defaultGain
    }

    // MARK: The ladder is the single source of truth (Feed floor + friendly units)

    func test_ladder_startsAtFeedFloor() {
        XCTAssertEqual(BucketLadder.rungs.first, 0, "rung 0 is the Feed floor (no bucketing)")
        XCTAssertEqual(BucketLadder.label(forRung: 0), "Feed")
    }

    func test_ladder_isMonotonicallyCoarser() {
        // Finest → coarsest: every rung's span is strictly larger than the one before (after the Feed floor).
        let spans = BucketLadder.rungs
        for i in 2..<spans.count {
            XCTAssertGreaterThan(spans[i], spans[i - 1], "rung \(i) must be coarser than rung \(i-1)")
        }
        XCTAssertEqual(spans[1], 60, "the finest non-Feed rung is 1 minute")
        XCTAssertEqual(spans.last, 604800, "the coarsest rung is 1 week")
    }

    func test_ladder_labelsAreFriendlyUnits() {
        XCTAssertEqual(BucketLadder.label(forSeconds: 0), "Feed")
        XCTAssertEqual(BucketLadder.label(forSeconds: 60), "1m")
        XCTAssertEqual(BucketLadder.label(forSeconds: 300), "5m")
        XCTAssertEqual(BucketLadder.label(forSeconds: 1800), "30m")
        XCTAssertEqual(BucketLadder.label(forSeconds: 3600), "1h")
        XCTAssertEqual(BucketLadder.label(forSeconds: 21600), "6h")
        XCTAssertEqual(BucketLadder.label(forSeconds: 86400), "1d")
        XCTAssertEqual(BucketLadder.label(forSeconds: 604800), "1wk")
    }

    func test_ladder_labelForRung_clampsOutOfRange() {
        XCTAssertEqual(BucketLadder.label(forRung: -5), "Feed")
        XCTAssertEqual(BucketLadder.label(forRung: 9999), "1wk")
    }

    // MARK: Continuous scale → ladder rung selection (the smooth pinch driver)

    func test_minScale_isFeedFloor() {
        XCTAssertEqual(StreamZoomScale.visibleRung(forScale: StreamZoomScale.minScale), 0,
                       "at the floor scale the visible granularity is Feed")
        XCTAssertEqual(StreamZoomScale.rungPosition(forScale: StreamZoomScale.minScale), 0, accuracy: 1e-9)
    }

    func test_scaleNeverGoesBelowFeedFloor() {
        // A scale below the floor (or a hard pinch-in past Feed) clamps to Feed — Feed is the floor (Item 6).
        XCTAssertEqual(StreamZoomScale.clampScale(0.1), StreamZoomScale.minScale, accuracy: 1e-9)
        XCTAssertEqual(StreamZoomScale.visibleRung(forScale: 0.01), 0)
    }

    func test_scaleAboveCeiling_clampsToCoarsestRung() {
        let coarsest = BucketLadder.count - 1
        XCTAssertEqual(StreamZoomScale.visibleRung(forScale: StreamZoomScale.maxScale * 10), coarsest,
                       "past the ceiling the coarsest (1wk) rung is selected and a further pinch does nothing")
    }

    func test_rungPosition_risesMonotonicallyWithScale() {
        // The continuous position is monotone increasing in the scale — a smooth driver, not jumpy.
        var last = StreamZoomScale.rungPosition(forScale: StreamZoomScale.minScale)
        for s in stride(from: 2.0, through: 4096.0, by: 64.0) {
            let pos = StreamZoomScale.rungPosition(forScale: CGFloat(s))
            XCTAssertGreaterThanOrEqual(pos, last, "rung position must not decrease as the scale grows")
            last = pos
        }
    }

    func test_scaleForRung_roundTripsToTheSameVisibleRung() {
        // The inverse map lands EXACTLY on each rung — seeding the scale from a saved rung resumes that rung.
        for rung in 0..<BucketLadder.count {
            let scale = StreamZoomScale.scale(forRung: rung)
            XCTAssertEqual(StreamZoomScale.visibleRung(forScale: scale), rung,
                           "scale(forRung: \(rung)) must select rung \(rung)")
        }
    }

    func test_visibleRung_hasHysteresisAroundARung() {
        // The rounding gives natural hysteresis: a small jitter around a rung stays on it; only crossing the
        // midpoint to the next rung flips. Sample either side of rung 4's exact scale.
        let exact = StreamZoomScale.scale(forRung: 4)
        XCTAssertEqual(StreamZoomScale.visibleRung(forScale: exact), 4)
        XCTAssertEqual(StreamZoomScale.visibleRung(forScale: exact * 1.05), 4, "a tiny pinch stays on the rung")
        XCTAssertEqual(StreamZoomScale.visibleRung(forScale: exact * 0.96), 4, "a tiny pinch the other way too")
    }

    // MARK: The live pinch step (system factor → continuous scale)

    func test_applyPinch_spreadZoomsIn_towardFeed() {
        // Per Apple's convention a SPREAD gives factor > 1 (zoom in); the Stream's scale should DECREASE
        // toward the Feed floor.
        let base = StreamZoomScale.scale(forRung: 6)   // somewhere in the middle
        let after = StreamZoomScale.applyPinch(base: base, factor: 1.5)
        XCTAssertLessThan(after, base, "spreading the fingers (factor>1) zooms IN — a smaller scale")
    }

    func test_applyPinch_pinchZoomsOut_towardWeeks() {
        let base = StreamZoomScale.scale(forRung: 6)
        let after = StreamZoomScale.applyPinch(base: base, factor: 0.66)
        XCTAssertGreaterThan(after, base, "pinching the fingers (factor<1) zooms OUT — a larger scale")
    }

    func test_applyPinch_isContinuous_notJustThresholds() {
        // A sequence of small incremental factors moves the scale smoothly across rungs (the smooth feel).
        var scale = StreamZoomScale.minScale
        var rungsSeen = Set<Int>()
        // Pinch out in many small steps; we should pass through intermediate rungs, not jump straight to 1wk.
        // Each 0.92 step multiplies the scale by ~1.087, so ~100 steps span the whole 2^12 ladder — use 140 to
        // comfortably reach (and clamp at) the coarsest rung while still crossing every rung in between.
        for _ in 0..<140 {
            scale = StreamZoomScale.applyPinch(base: scale, factor: 0.92)
            rungsSeen.insert(StreamZoomScale.visibleRung(forScale: scale))
        }
        XCTAssertGreaterThan(rungsSeen.count, 4, "a continuous pinch passes through several intermediate rungs")
        XCTAssertTrue(rungsSeen.contains(BucketLadder.count - 1), "and eventually reaches the coarsest rung")
    }

    func test_tunedPinchFactor_boostsTinyMovementAndDampsFastTicks() {
        XCTAssertGreaterThan(StreamZoomScale.tunedPinchFactor(1.02), 1.02,
                             "small zoom-in movement should start responding without a dead zone")
        XCTAssertLessThan(StreamZoomScale.tunedPinchFactor(2.2), 2.2,
                          "fast recognizer ticks are softened so zoom-in does not overshoot")
        XCTAssertLessThan(StreamZoomScale.tunedPinchFactor(0.98), 0.98,
                          "small zoom-out movement gets symmetric early response")
        XCTAssertGreaterThan(StreamZoomScale.tunedPinchFactor(0.3), 0.3,
                             "fast zoom-out ticks are also damped")
    }

    func test_cumulativePinch_smallSpreadAdvancesFourColumnsToThree() {
        // F10 regression: on a hot device SwiftUI can drop gesture ticks. The grid path must map cumulative
        // finger distance from the gesture-start scale, not a capped per-delivered-frame delta that feels
        // sticky. Positions are the log-linear ramp's bands at width 370 (#606); the gain is pinned explicitly
        // (3.0 — this test's own constant, independent of the shipped default) so a device-tuned Developer
        // slider can never skew the math.
        StreamZoomScale.cumulativeGain = 3.0
        let feedWidth: CGFloat = 370
        let base = StreamZoomScale.scale(forRungPosition: 9.0)
        XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: feedWidth,
                                                    rungPosition: StreamZoomScale.rungPosition(forScale: base)), 4)

        let after = StreamZoomScale.applyCumulativePinch(base: base, magnification: 1.2)
        XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: feedWidth,
                                                    rungPosition: StreamZoomScale.rungPosition(forScale: after)), 3,
                       "a small spread from the 4-column band should respond immediately and proportionally")
    }

    func test_cumulativePinch_moderateSpreadDoesNotSkipStraightToFeed() {
        StreamZoomScale.cumulativeGain = 3.0
        let feedWidth: CGFloat = 370
        let base = StreamZoomScale.scale(forRungPosition: 9.0)

        let after = StreamZoomScale.applyCumulativePinch(base: base, magnification: 1.8)
        let pos = StreamZoomScale.rungPosition(forScale: after)
        XCTAssertGreaterThan(pos, 4.0, "a moderate spread must not jump straight to the Feed floor")
        XCTAssertEqual(StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: pos), 2,
                       "it should advance through the intermediate 2-column band")
    }

    func test_cumulativePinch_feedPinchOutRemainsTwoStage() {
        // F9 guard: a small pinch-out from Feed should not immediately explode into the multi-column grid.
        StreamZoomScale.cumulativeGain = 3.0
        let small = StreamZoomScale.applyCumulativePinch(base: StreamZoomScale.minScale, magnification: 0.90)
        XCTAssertLessThan(StreamZoomScale.rungPosition(forScale: small), 0.5,
                          "small pinch-out stays in the Feed-floor stage")

        let deliberate = StreamZoomScale.applyCumulativePinch(base: StreamZoomScale.minScale, magnification: 0.82)
        XCTAssertGreaterThanOrEqual(StreamZoomScale.rungPosition(forScale: deliberate), 0.5,
                                    "a deliberate second-stage pinch-out reaches the grid")
    }

    func test_applyPinch_clampsAtBothEnds() {
        // Hard spread past Feed clamps to the floor; hard pinch past 1wk clamps to the ceiling.
        XCTAssertEqual(StreamZoomScale.applyPinch(base: StreamZoomScale.minScale, factor: 8),
                       StreamZoomScale.minScale, accuracy: 1e-6, "can't zoom in past Feed")
        XCTAssertEqual(StreamZoomScale.applyPinch(base: StreamZoomScale.maxScale, factor: 0.1),
                       StreamZoomScale.maxScale, accuracy: 1e-6, "can't zoom out past 1wk")
    }

    func test_applyPinch_zeroOrNegativeFactor_isIgnored() {
        let base = StreamZoomScale.scale(forRung: 3)
        XCTAssertEqual(StreamZoomScale.applyPinch(base: base, factor: 0), base, accuracy: 1e-9)
        XCTAssertEqual(StreamZoomScale.applyPinch(base: base, factor: -2), base, accuracy: 1e-9)
    }
}
