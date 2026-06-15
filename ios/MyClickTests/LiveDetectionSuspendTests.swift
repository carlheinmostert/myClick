// MyClickTests/LiveDetectionSuspendTests.swift
import XCTest
@testable import MyClick

/// Unit coverage for the live-detection burst-suspend lever (wave-suspend-detect — the rapid-fire MEMORY /
/// Jetsam fix). `LiveDetectionSuspend.shouldRunLiveDetection` is the ONE place the viewfinder decides whether
/// to run the live overlay detect -> embed -> match while a capture burst is being obscured. The decision is a
/// pure two-input boolean, so it gets a deterministic table-driven test: no camera, no images, no timing.
final class LiveDetectionSuspendTests: XCTestCase {

    // MARK: - The pure suspend decision (the lever's whole contract)

    /// With the lever ON, detection runs normally UNLESS a burst is in flight — then it is skipped (the
    /// lever). This is the only case that skips: lever on AND burst in flight.
    func test_leverOn_skipsOnlyDuringBurst() {
        // Burst in flight + lever on -> SKIP detection (free the working set for the obscure pass).
        XCTAssertFalse(LiveDetectionSuspend.shouldRunLiveDetection(burstInFlight: true, pauseEnabled: true))
        // No burst + lever on -> run detection as normal.
        XCTAssertTrue(LiveDetectionSuspend.shouldRunLiveDetection(burstInFlight: false, pauseEnabled: true))
    }

    /// With the lever OFF (the A/B baseline / old behaviour), detection ALWAYS runs — even mid-burst. The
    /// toggle being off must reproduce exactly the pre-lever behaviour.
    func test_leverOff_alwaysRuns_evenDuringBurst() {
        XCTAssertTrue(LiveDetectionSuspend.shouldRunLiveDetection(burstInFlight: true, pauseEnabled: false))
        XCTAssertTrue(LiveDetectionSuspend.shouldRunLiveDetection(burstInFlight: false, pauseEnabled: false))
    }

    /// `isSuspended` is the exact complement of `shouldRunLiveDetection` — suspended iff the overlay pass is
    /// skipped — across all four input combinations.
    func test_isSuspended_isTheComplementOfShouldRun() {
        for burst in [false, true] {
            for pause in [false, true] {
                let run = LiveDetectionSuspend.shouldRunLiveDetection(burstInFlight: burst, pauseEnabled: pause)
                let suspended = LiveDetectionSuspend.isSuspended(burstInFlight: burst, pauseEnabled: pause)
                XCTAssertEqual(run, !suspended, "run/suspended must be complements (burst=\(burst), pause=\(pause))")
                // And only the one corner suspends.
                XCTAssertEqual(suspended, burst && pause)
            }
        }
    }

    // MARK: - The lock-guarded controller the camera queue reads

    /// The controller defaults to the lever ON and no burst, so it RUNS detection at construction.
    func test_controller_defaultsToRunning() {
        XCTAssertTrue(LiveDetectionSuspendController(pauseEnabled: true).shouldRunLiveDetection())
    }

    /// Setting a burst in flight while the lever is on suspends detection; ending the burst resumes it.
    func test_controller_burstTransitionsFlipTheDecision() {
        let c = LiveDetectionSuspendController(pauseEnabled: true)
        XCTAssertTrue(c.shouldRunLiveDetection())   // no burst yet
        c.setBurstInFlight(true)
        XCTAssertFalse(c.shouldRunLiveDetection())  // burst started -> suspend
        c.setBurstInFlight(false)
        XCTAssertTrue(c.shouldRunLiveDetection())   // burst drained -> resume
    }

    /// Turning the lever OFF mid-burst resumes detection immediately (the A/B baseline), and turning it back
    /// on while the burst is still in flight re-suspends — both inputs are honoured live.
    func test_controller_leverFlipIsHonouredLive() {
        let c = LiveDetectionSuspendController(pauseEnabled: true)
        c.setBurstInFlight(true)
        XCTAssertFalse(c.shouldRunLiveDetection())  // suspended
        c.setPauseEnabled(false)
        XCTAssertTrue(c.shouldRunLiveDetection())   // lever off -> run even mid-burst (baseline)
        c.setPauseEnabled(true)
        XCTAssertFalse(c.shouldRunLiveDetection())  // lever on again, still mid-burst -> re-suspend
    }
}
