// MyClickTests/LiveDetectionCadenceTests.swift
import XCTest
@testable import MyClick

/// Unit coverage for the live-detection throttle gate (build-417 cpu_resource fix). `LiveDetectionCadence`
/// is the ONE place the viewfinder (and the device load probe) decide whether a preview frame runs the heavy
/// detect -> embed -> match pass; throttling that to ~6fps is the core of the fix, so the decision logic gets
/// a deterministic, clock-injected test. No camera, no images — pure time-since-last logic.
final class LiveDetectionCadenceTests: XCTestCase {

    /// `minInterval == 0` (the default / baseline) admits EVERY frame — the pre-throttle behaviour the
    /// baseline build measures.
    func test_zeroInterval_admitsEveryFrame() {
        var cadence = LiveDetectionCadence(minInterval: 0)
        XCTAssertTrue(cadence.shouldDetect(at: 0.0))
        XCTAssertTrue(cadence.shouldDetect(at: 0.0))    // same instant, still admitted
        XCTAssertTrue(cadence.shouldDetect(at: 0.001))
        XCTAssertTrue(cadence.shouldDetect(at: 0.002))
    }

    /// The FIRST frame always detects (the viewfinder must show a decided, fail-closed frame immediately),
    /// regardless of the interval.
    func test_firstFrameAlwaysDetects() {
        var cadence = LiveDetectionCadence(minInterval: 1.0 / 6.0)
        XCTAssertTrue(cadence.shouldDetect(at: 12.34))   // arbitrary first timestamp
    }

    /// Within one interval of the last admitted detection, the gate SKIPS (a preview-only frame); at or past
    /// the interval it admits again. Uses the shipped ~6fps interval (1/6 s).
    func test_throttle_skipsWithinInterval_admitsAtBoundary() {
        let interval = 1.0 / 6.0
        var cadence = LiveDetectionCadence(minInterval: interval)
        XCTAssertTrue(cadence.shouldDetect(at: 0.0))                 // first frame: detect, records t=0
        XCTAssertFalse(cadence.shouldDetect(at: interval - 0.001))  // just inside the interval: skip
        XCTAssertFalse(cadence.shouldDetect(at: interval / 2))      // mid-interval: skip
        XCTAssertTrue(cadence.shouldDetect(at: interval))           // exactly at the boundary: detect
    }

    /// After an admitted detection, the NEXT interval is measured from THAT detection's time, not the
    /// original — i.e. the gate paces detections, it doesn't bunch them. Two admits an interval apart, with
    /// skips strictly between.
    func test_admittedDetectionResetsTheWindow() {
        let interval = 1.0 / 6.0
        var cadence = LiveDetectionCadence(minInterval: interval)
        XCTAssertTrue(cadence.shouldDetect(at: 0.0))                 // detect @0, window -> [0, interval)
        XCTAssertFalse(cadence.shouldDetect(at: 0.10))              // skip (0.10 < 1/6 ≈ 0.1667)
        XCTAssertTrue(cadence.shouldDetect(at: 0.20))               // detect @0.20, window -> [0.20, ...)
        XCTAssertFalse(cadence.shouldDetect(at: 0.30))             // 0.30 - 0.20 = 0.10 < interval: skip
        XCTAssertTrue(cadence.shouldDetect(at: 0.40))             // 0.40 - 0.20 = 0.20 >= interval: detect
    }

    /// A SKIPPED frame does NOT advance the window — the next admit is still measured from the last ADMITTED
    /// detection, so a burst of skipped preview frames never starves detection past one interval.
    func test_skippedFrameDoesNotAdvanceWindow() {
        let interval = 1.0 / 6.0
        var cadence = LiveDetectionCadence(minInterval: interval)
        XCTAssertTrue(cadence.shouldDetect(at: 0.0))      // detect @0
        XCTAssertFalse(cadence.shouldDetect(at: 0.05))    // skip (does not record)
        XCTAssertFalse(cadence.shouldDetect(at: 0.10))    // skip (does not record)
        // Still measured from t=0, so the interval boundary is unchanged at 1/6 s.
        XCTAssertTrue(cadence.shouldDetect(at: interval))
    }
}
