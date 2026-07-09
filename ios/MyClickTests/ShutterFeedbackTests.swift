// MyClickTests/ShutterFeedbackTests.swift
import XCTest
@testable import MyClick

/// Pins the synchronous-shutter-feedback contract (issue #153 item 55, Carl: rapid shooting — "after I stop
/// pressing, the camera keeps audibly/haptically going off"). The contract is decided by the pure
/// `ShutterTiming` law and the single `ShutterFeedback` seam, so these tests own it headless: N rapid presses
/// produce N feedback fires AT PRESS TIME, every fire lands within the press window, and ZERO fires trail the
/// last press. The async pipeline (`pipelineCompleted`) may land whenever — it is the silent background work.
final class ShutterFeedbackTests: XCTestCase {

    // MARK: - The seam fires exactly once per call, synchronously

    func test_recordingFeedback_countsEachFire() {
        let feedback = RecordingShutterFeedback()
        XCTAssertEqual(feedback.count, 0)
        for _ in 0..<7 { feedback.fire() }
        // N fires -> N recorded. The seam never coalesces or drops a fire.
        XCTAssertEqual(feedback.count, 7)
        XCTAssertEqual(feedback.firedAt.count, 7)
    }

    func test_recordingFeedback_onFireHookRunsSynchronouslyInsideFire() {
        let feedback = RecordingShutterFeedback()
        var hookCalls = 0
        feedback.onFire = { hookCalls += 1 }
        feedback.fire()
        feedback.fire()
        // The hook fires synchronously inside fire(), so it is already at 2 with no awaiting.
        XCTAssertEqual(hookCalls, 2)
    }

    // MARK: - ViewfinderModel fires the cue synchronously at the press (N presses -> N fires)

    @MainActor
    func test_model_firesFeedbackSynchronouslyOncePerPress() {
        let store = tempStore()
        let feedback = RecordingShutterFeedback()
        let model = ViewfinderModel(store: store, shutterFeedback: feedback)

        // Rapid fire: the cue is fired SYNCHRONOUSLY inside shutter() (before the async grab Task), so after
        // N synchronous calls the count is exactly N — no waiting on the pipeline, which is the whole point
        // (the feedback must land with the finger, not when processing completes).
        let presses = 10
        for _ in 0..<presses { model.shutter() }
        XCTAssertEqual(feedback.count, presses,
                       "each press must fire the cue exactly once, synchronously at the press")
    }

    @MainActor
    func test_model_feedbackFiresEvenWhenCaptureWillFail() {
        // No camera is started in a unit test, so the async grab fails — but the press-time cue must STILL
        // have fired (failure at press is acceptable; it marks the user's commitment, item 55). The fire is
        // synchronous and ahead of the failing async grab Task, so it is already counted the instant
        // shutter() returns, with no waiting on the (doomed) pipeline.
        let feedback = RecordingShutterFeedback()
        let model = ViewfinderModel(store: tempStore(), shutterFeedback: feedback)
        model.shutter()
        XCTAssertEqual(feedback.count, 1)
    }

    // MARK: - Live Photo press parity with Photo (ORTU build 1545 follow-on)

    @MainActor
    func test_model_liveCapture_firesPhotoShutterFeedbackOnce() {
        // Live one-tap capture must feel like Photo: same haptic + shutterFlash bump at press instant.
        let feedback = RecordingShutterFeedback()
        let model = ViewfinderModel(store: tempStore(), shutterFeedback: feedback)
        model.captureModeStub = .live
        let flashBefore = model.shutterFlash

        model.shutterPressed()

        XCTAssertEqual(feedback.count, 1,
                       "Live capture start must fire the Photo shutter haptic exactly once")
        XCTAssertEqual(model.shutterFlash, flashBefore &+ 1,
                       "Live capture start must bump shutterFlash (screen blink) like Photo")
    }

    @MainActor
    func test_model_videoStartStop_doesNotFirePhotoShutterFeedback() {
        // Video must keep today's feel — no Photo blink/haptic on start or stop.
        let feedback = RecordingShutterFeedback()
        let model = ViewfinderModel(store: tempStore(), shutterFeedback: feedback)
        model.captureModeStub = .video
        let flashBefore = model.shutterFlash

        model.shutterPressed()   // start (sim: CameraSession no-ops)
        model.shutterPressed()   // stop

        XCTAssertEqual(feedback.count, 0,
                       "Video start/stop must not fire the Photo shutter haptic")
        XCTAssertEqual(model.shutterFlash, flashBefore,
                       "Video start/stop must not bump shutterFlash")
    }

    @MainActor
    func test_model_liveEarlyStop_doesNotFireAgain() {
        // Second press while Live is recording is an escape hatch stop — not a second shutter.
        let feedback = RecordingShutterFeedback()
        let model = ViewfinderModel(store: tempStore(), shutterFeedback: feedback)
        model.captureModeStub = .live

        model.shutterPressed()   // start → one fire; recordVideo() sets isRecordingVideo
        XCTAssertEqual(feedback.count, 1)
        XCTAssertTrue(model.isRecordingVideo,
                      "Live start must mark recording so a second press is early-stop")
        let flashAfterStart = model.shutterFlash

        model.shutterPressed()   // early stop

        XCTAssertEqual(feedback.count, 1,
                       "Live early-stop must not fire a second Photo shutter haptic")
        XCTAssertEqual(model.shutterFlash, flashAfterStart,
                       "Live early-stop must not bump shutterFlash again")
    }

    // MARK: - The pure timing law (the contract a rig asserts)

    /// Build a timeline from a compact script of (kind, atSeconds) so each case reads like a story.
    private func timeline(_ entries: [(ShutterEventLog.Kind, TimeInterval)]) -> [ShutterEventLog.Event] {
        entries.map { ShutterEventLog.Event(kind: $0.0, at: $0.1) }
    }

    func test_timing_pressThenImmediateFire_isSynchronous_andContractHolds() {
        // 4 presses, each followed ~1ms later by its fire — the synchronous case.
        var script: [(ShutterEventLog.Kind, TimeInterval)] = []
        for i in 0..<4 {
            let t = Double(i) * 0.2
            script.append((.shutterPressed, t))
            script.append((.feedbackFired, t + 0.001))
        }
        let events = timeline(script)
        let worst = ShutterTiming.worstFeedbackGapMs(in: events)
        XCTAssertNotNil(worst)
        XCTAssertLessThanOrEqual(worst!, ShutterTiming.feedbackWindowMs)
        XCTAssertTrue(ShutterTiming.isContractSatisfied(events))
    }

    func test_timing_fireTrailingAfterLastPress_violatesContract() {
        // The BUG: a fire that lands well after the last press (a queued capture-commit sound trailing the
        // burst). 1 press at t=0, then a fire at t=0.5s (500ms later) — far outside the 150ms window.
        let events = timeline([
            (.shutterPressed, 0.0),
            (.feedbackFired, 0.001),    // the good, synchronous one
            (.feedbackFired, 0.5),      // the trailing one — the contract violation
        ])
        let worst = ShutterTiming.worstFeedbackGapMs(in: events)
        XCTAssertNotNil(worst)
        XCTAssertGreaterThan(worst!, ShutterTiming.feedbackWindowMs)
        XCTAssertFalse(ShutterTiming.isContractSatisfied(events),
                       "a fire trailing the last press is exactly the item-55 bug; the contract must reject it")
    }

    func test_timing_fireWithNoPrecedingPress_isWorstPossibleGap() {
        // A fire before any press can't be synchronous with a finger — treated as the worst possible gap so
        // any window comparison fails loud.
        let events = timeline([(.feedbackFired, 0.0)])
        let worst = ShutterTiming.worstFeedbackGapMs(in: events)
        XCTAssertEqual(worst, .greatestFiniteMagnitude)
        XCTAssertFalse(ShutterTiming.isContractSatisfied(events))
    }

    func test_timing_pipelineCompletedMayTrailFreely_contractStillHolds() {
        // The async pipeline is FREE to land after the burst — it is the silent background work (#232). A
        // pipelineCompleted long after the last press must NOT break the contract (it bears on no feedback).
        let events = timeline([
            (.shutterPressed, 0.0),
            (.feedbackFired, 0.001),
            (.shutterPressed, 0.1),
            (.feedbackFired, 0.101),
            (.pipelineCompleted, 2.0),   // trails by ~1.9s — perfectly fine
            (.pipelineCompleted, 2.4),
        ])
        XCTAssertTrue(ShutterTiming.isContractSatisfied(events),
                      "pipelineCompleted may trail freely; only feedbackFired must stay synchronous")
        // And the worst feedback gap is still tiny (the trailing completes don't count).
        XCTAssertLessThanOrEqual(ShutterTiming.worstFeedbackGapMs(in: events)!, ShutterTiming.feedbackWindowMs)
    }

    func test_timing_pressWithoutAFire_violatesContract() {
        // A press that never produced a fire (a dropped cue) breaks the one-to-one count, so the contract
        // must reject it even though no gap is "too large".
        let events = timeline([
            (.shutterPressed, 0.0),
            (.feedbackFired, 0.001),
            (.shutterPressed, 0.1),     // no fire for this one
        ])
        XCTAssertFalse(ShutterTiming.isContractSatisfied(events))
    }

    func test_timing_emptyTimeline_hasNoGap_andTriviallySatisfiesContract() {
        XCTAssertNil(ShutterTiming.worstFeedbackGapMs(in: []))
        XCTAssertTrue(ShutterTiming.isContractSatisfied([]))
    }

    // MARK: - helpers

    private func tempStore() -> RosterStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return RosterStore(fileURL: url)
    }
}
