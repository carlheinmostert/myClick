import XCTest
import CoreGraphics
@testable import MyClick

/// Tests for the per-pose re-centre cadence ("snap -> confirm -> re-centre -> next"): the pure frontal
/// decision (`EnrolmentModel.isFrontal`), the held-stability gate (`RecentreGate`), and the synthesised
/// always-audible shutter's WAV shape. The live capture + AVAudioPlayer can't run on the sim, so these cover
/// the decision logic and the byte-level WAV, not the audio route.
final class RecentreGateTests: XCTestCase {

    // MARK: - The frontal decision (EnrolmentModel.isFrontal)

    /// A dead-centre face reads frontal on both cameras.
    func test_isFrontal_deadCentreIsFrontal() {
        XCTAssertTrue(EnrolmentModel.isFrontal(yaw: 0, pitch: 0, cameraIsFront: true))
        XCTAssertTrue(EnrolmentModel.isFrontal(yaw: 0, pitch: 0, cameraIsFront: false))
    }

    /// Just inside the tolerance on BOTH axes is frontal; just outside on either axis is not. Front camera:
    /// y = yaw, p = -pitch, and the gate is symmetric, so a yaw or pitch magnitude just under the tolerance
    /// passes and just over fails.
    func test_isFrontal_honoursToleranceOnBothAxes() {
        let tol = EnrolmentModel.recentreTolerance
        XCTAssertTrue(EnrolmentModel.isFrontal(yaw: tol - 0.01, pitch: 0, cameraIsFront: true),
                      "yaw just inside the tolerance is frontal")
        XCTAssertFalse(EnrolmentModel.isFrontal(yaw: tol + 0.01, pitch: 0, cameraIsFront: true),
                       "yaw just outside the tolerance is not frontal")
        XCTAssertTrue(EnrolmentModel.isFrontal(yaw: 0, pitch: tol - 0.01, cameraIsFront: true),
                      "pitch just inside the tolerance is frontal")
        XCTAssertFalse(EnrolmentModel.isFrontal(yaw: 0, pitch: tol + 0.01, cameraIsFront: true),
                       "pitch just outside the tolerance is not frontal")
    }

    /// A clearly-turned profile (the kind of pose the sweep just captured) is NOT frontal — so a subject
    /// holding their turn after a pose banks keeps waiting in the re-centre beat.
    func test_isFrontal_aTurnedProfileIsNotFrontal() {
        XCTAssertFalse(EnrolmentModel.isFrontal(yaw: 0.5, pitch: 0, cameraIsFront: true),
                       "a clear left/right turn is not a frontal re-centre")
        XCTAssertFalse(EnrolmentModel.isFrontal(yaw: 0, pitch: 0.5, cameraIsFront: true),
                       "a clear up/down nod is not a frontal re-centre")
    }

    /// The re-centre tolerance is deliberately a touch WIDER than the `.straight` capture gate's centre, so a
    /// relaxed return to centre passes the beat without demanding a precise straight capture pose.
    func test_recentreTolerance_isWiderThanStraightCaptureGate() {
        // The `.straight` gate uses center = 0.12 (the matches() default); re-centre is wider.
        XCTAssertGreaterThan(EnrolmentModel.recentreTolerance, 0.12,
                             "re-centre accepts a looser return than the precise straight capture gate")
    }

    // MARK: - The held-frontal gate (RecentreGate)

    /// A non-frontal frame never satisfies and never starts a hold.
    func test_gate_nonFrontalStaysWaiting() {
        var gate = RecentreGate(holdSeconds: 0.3)
        XCTAssertEqual(gate.update(isFrontal: false, at: 100.0), .waiting)
        XCTAssertEqual(gate.update(isFrontal: false, at: 100.5), .waiting)
        XCTAssertNil(gate.frontalSince, "no hold begins while non-frontal")
    }

    /// The first frontal frame starts the hold and reports `.holding` (not yet satisfied).
    func test_gate_firstFrontalFrameHoldsNotSatisfied() {
        var gate = RecentreGate(holdSeconds: 0.3)
        XCTAssertEqual(gate.update(isFrontal: true, at: 100.0), .holding,
                       "the first frontal frame begins the hold but has not held long enough")
        XCTAssertEqual(gate.frontalSince, 100.0, "the hold's start instant is recorded")
    }

    /// A continuous frontal hold reaching `holdSeconds` reports `.satisfied`. (Times are nudged just past the
    /// boundary to avoid binary floating-point boundary noise — 100.3 - 100.0 is 0.2999... in Double.)
    func test_gate_satisfiedAfterContinuousHold() {
        var gate = RecentreGate(holdSeconds: 0.3)
        XCTAssertEqual(gate.update(isFrontal: true, at: 100.0), .holding)    // start
        XCTAssertEqual(gate.update(isFrontal: true, at: 100.2), .holding)    // 0.2 < 0.3
        XCTAssertEqual(gate.update(isFrontal: true, at: 100.31), .satisfied) // 0.31 >= 0.3
    }

    /// The hold must be UNBROKEN: a single non-frontal frame mid-hold resets the clock, so a frame passing
    /// THROUGH frontal on the way to the next pose never advances the sweep.
    func test_gate_brokenHoldRestartsTheClock() {
        var gate = RecentreGate(holdSeconds: 0.3)
        XCTAssertEqual(gate.update(isFrontal: true, at: 100.0), .holding)   // hold starts
        XCTAssertEqual(gate.update(isFrontal: true, at: 100.25), .holding)  // 0.25 in
        XCTAssertEqual(gate.update(isFrontal: false, at: 100.28), .waiting) // BREAK — clock resets
        XCTAssertNil(gate.frontalSince, "a broken hold forgets its start")
        // Now frontal again: the hold restarts from here, so it is NOT immediately satisfied even though more
        // than holdSeconds has passed since the FIRST frontal frame.
        XCTAssertEqual(gate.update(isFrontal: true, at: 100.30), .holding,
                       "the hold restarts after a break — total elapsed since first frontal does not count")
        XCTAssertEqual(gate.update(isFrontal: true, at: 100.61), .satisfied,
                       "a fresh unbroken hold of holdSeconds satisfies")
    }

    /// `reset()` forgets any in-progress hold, so the next beat starts clean.
    func test_gate_resetClearsTheHold() {
        var gate = RecentreGate(holdSeconds: 0.3)
        _ = gate.update(isFrontal: true, at: 100.0)
        XCTAssertNotNil(gate.frontalSince)
        gate.reset()
        XCTAssertNil(gate.frontalSince, "reset forgets the in-progress hold")
        // After reset, a frontal frame at a much later time starts a fresh hold (not instantly satisfied).
        XCTAssertEqual(gate.update(isFrontal: true, at: 200.0), .holding)
    }

    // MARK: - The synthesised always-audible shutter (WAV shape)

    /// The synthesised click decodes to a non-trivial WAV: a canonical RIFF/WAVE header and a non-empty PCM
    /// data chunk. (We can't sound it on the sim, but we can prove the bytes are a real, playable WAV.)
    func test_shutterWAV_isACanonicalNonEmptyWAV() {
        guard let data = EnrolmentShutter.makeShutterWAV() else {
            return XCTFail("the shutter WAV must synthesise")
        }
        XCTAssertGreaterThan(data.count, 44, "a real WAV is more than just its 44-byte header")
        // RIFF....WAVE magic at the canonical offsets.
        let bytes = [UInt8](data)
        XCTAssertEqual(Array(bytes[0..<4]), Array("RIFF".utf8), "starts with the RIFF chunk id")
        XCTAssertEqual(Array(bytes[8..<12]), Array("WAVE".utf8), "declares the WAVE form")
        XCTAssertEqual(Array(bytes[12..<16]), Array("fmt ".utf8), "carries an fmt chunk")
        // The data chunk id appears after the 16-byte PCM fmt chunk (offset 36).
        XCTAssertEqual(Array(bytes[36..<40]), Array("data".utf8), "carries a data chunk")
    }

    /// The click is DETERMINISTIC (seeded PRNG), so the same bytes are produced every build — the test can
    /// trust its shape, and the asset is reproducible.
    func test_shutterWAV_isDeterministic() {
        let a = EnrolmentShutter.makeShutterWAV()
        let b = EnrolmentShutter.makeShutterWAV()
        XCTAssertEqual(a, b, "the synthesised click is byte-identical across calls")
    }
}
