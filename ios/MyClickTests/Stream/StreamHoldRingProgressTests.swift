import XCTest
@testable import MyClick

/// The pure press-duration → ring fraction (`StreamHoldRingProgress.fraction`) that drives the Live cell's
/// centre hold-ring (`Circle().trim(from: 0, to: fraction)`, the `ActionTile` racing-ring pattern). No SwiftUI
/// host — the view can never drift from this clamped ramp.
final class StreamHoldRingProgressTests: XCTestCase {

    private let duration = StreamHoldRingProgress.defaultDuration   // ~1.5s

    func test_zeroElapsed_isEmptyRing() {
        XCTAssertEqual(StreamHoldRingProgress.fraction(elapsed: 0, duration: duration), 0, accuracy: 0.0001)
    }

    func test_halfElapsed_isHalfRing() {
        XCTAssertEqual(StreamHoldRingProgress.fraction(elapsed: duration / 2, duration: duration),
                       0.5, accuracy: 0.0001, "the ring is half-raced at half the hold")
    }

    func test_fullElapsed_isFullRing() {
        XCTAssertEqual(StreamHoldRingProgress.fraction(elapsed: duration, duration: duration),
                       1, accuracy: 0.0001)
    }

    func test_pastFull_clampsToOne() {
        XCTAssertEqual(StreamHoldRingProgress.fraction(elapsed: duration * 3, duration: duration),
                       1, accuracy: 0.0001, "holding past the window never overshoots a full ring")
    }

    func test_negativeElapsed_clampsToZero() {
        XCTAssertEqual(StreamHoldRingProgress.fraction(elapsed: -1, duration: duration),
                       0, accuracy: 0.0001)
    }

    func test_monotonicNonDecreasing_acrossTheHold() {
        var last: CGFloat = -1
        for step in 0...10 {
            let elapsed = duration * Double(step) / 10.0
            let f = StreamHoldRingProgress.fraction(elapsed: elapsed, duration: duration)
            XCTAssertGreaterThanOrEqual(f, last, "the racing ring only ever grows as the press is held")
            last = f
        }
    }

    // MARK: Degenerate duration ⇒ step, never a divide-by-zero NaN

    func test_zeroDuration_stepsToFullOncePressed() {
        XCTAssertEqual(StreamHoldRingProgress.fraction(elapsed: 0, duration: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(StreamHoldRingProgress.fraction(elapsed: 0.01, duration: 0), 1, accuracy: 0.0001,
                       "a non-positive duration degrades to a step, not a NaN")
    }

    func test_customDuration_scales() {
        XCTAssertEqual(StreamHoldRingProgress.fraction(elapsed: 1, duration: 2), 0.5, accuracy: 0.0001)
    }
}
