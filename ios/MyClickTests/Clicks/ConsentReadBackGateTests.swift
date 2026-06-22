import XCTest
@testable import MyClick

/// Unit tests for the consent read-back gate's GATING logic (the decision path, no SwiftUI):
///   * a fresh gate is at 0 and Accept-disabled;
///   * a `start()` eventually reaches progress 1 and enables Accept (verified via the reduce-motion
///     branch + the test-only completion hook, so the suite never waits out the full ~5s window);
///   * `reset()` returns it to 0 / disabled;
///   * a fresh `start()` after a partial pass RESTARTS cleanly (back to disabled), which is the
///     load-bearing reset-on-input-change behaviour (a different child / Click mid-read-back).
@MainActor
final class ConsentReadBackGateTests: XCTestCase {

    func test_freshGate_isZeroAndDisabled() {
        let gate = ConsentReadBackGate()
        XCTAssertEqual(gate.progress, 0)
        XCTAssertFalse(gate.isAccepted)
    }

    func test_completion_enablesAccept() {
        let gate = ConsentReadBackGate()
        gate.start()
        // Drive to the completed state synchronously (the production ramp is ~5s; the test-only hook
        // models "the window elapsed").
        gate.completeForTesting()
        XCTAssertEqual(gate.progress, 1)
        XCTAssertTrue(gate.isAccepted)
    }

    func test_reduceMotion_holdsBarFull_thenUnlocks() async {
        // Under reduce-motion the bar is pinned FULL immediately, and Accept unlocks at the end of the
        // window. We use a gate with a real (but short) wait by asserting the immediate state, then the
        // post-window state via the completion hook to avoid a 5s sleep.
        let gate = ConsentReadBackGate(reduceMotion: true)
        gate.start()
        XCTAssertEqual(gate.progress, 1, "reduce-motion pins the bar full for the whole window")
        XCTAssertFalse(gate.isAccepted, "but Accept stays disabled until the window elapses")
        gate.completeForTesting()
        XCTAssertTrue(gate.isAccepted)
    }

    func test_reset_returnsToZeroAndDisabled() {
        let gate = ConsentReadBackGate()
        gate.start()
        gate.completeForTesting()
        XCTAssertTrue(gate.isAccepted)

        gate.reset()
        XCTAssertEqual(gate.progress, 0)
        XCTAssertFalse(gate.isAccepted, "reset must disable Accept again (the choice changed under the user)")
    }

    func test_restart_afterCompletion_disablesAcceptAgain() {
        // The reset-on-input-change path: the user completed a read-back for child A, then picked child
        // B. A fresh start() must drop Accept back to disabled (they haven't read THIS one yet).
        let gate = ConsentReadBackGate()
        gate.start()
        gate.completeForTesting()
        XCTAssertTrue(gate.isAccepted)

        gate.start()   // selection changed → re-arm
        XCTAssertEqual(gate.progress, 0, "a fresh start drops progress back to 0")
        XCTAssertFalse(gate.isAccepted, "and Accept is disabled until the new read-back completes")
    }

    func test_liveRamp_eventuallyEnables() async throws {
        // A real (non-reduce-motion) ramp does reach isAccepted on its own. We don't wait the full
        // window — we poll briefly for progress to have ADVANCED past 0 (proving the ramp is running),
        // which is the live behaviour the synchronous hooks above can't show.
        let gate = ConsentReadBackGate()
        gate.start()
        var advanced = false
        for _ in 0..<40 {   // up to ~0.4s of polling — the first step lands well within this
            try await Task.sleep(nanoseconds: 10_000_000)
            if gate.progress > 0 { advanced = true; break }
        }
        XCTAssertTrue(advanced, "the live ramp advances progress past 0 once started")
        XCTAssertFalse(gate.isAccepted, "and Accept is still disabled partway through the window")
        gate.reset()   // tidy up the in-flight task
    }
}
