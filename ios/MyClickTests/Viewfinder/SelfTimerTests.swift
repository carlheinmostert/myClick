// MyClickTests/Viewfinder/SelfTimerTests.swift
//
// Self-timer delay + ViewfinderModel shutter gate (design 2026-07-23).

import XCTest
@testable import MyClick

final class SelfTimerTests: XCTestCase {

    // MARK: - Delay value type

    func test_delay_secondsAndLabels() {
        XCTAssertEqual(SelfTimerDelay.off.seconds, 0)
        XCTAssertEqual(SelfTimerDelay.three.seconds, 3)
        XCTAssertEqual(SelfTimerDelay.five.seconds, 5)
        XCTAssertEqual(SelfTimerDelay.ten.seconds, 10)
        XCTAssertEqual(SelfTimerDelay.off.shortLabel, "Off")
        XCTAssertEqual(SelfTimerDelay.three.shortLabel, "3s")
        XCTAssertEqual(SelfTimerDelay.off.statusExample, "reset")
        XCTAssertEqual(SelfTimerDelay.five.statusExample, "delay")
        XCTAssertNil(SelfTimerDelay.off.badgeText)
        XCTAssertEqual(SelfTimerDelay.ten.badgeText, "10")
    }

    func test_delay_handAngles_matchApproachD() {
        XCTAssertEqual(SelfTimerDelay.off.handAngleDegrees, 0)
        XCTAssertEqual(SelfTimerDelay.three.handAngleDegrees, 45)
        XCTAssertEqual(SelfTimerDelay.five.handAngleDegrees, 120)
        XCTAssertEqual(SelfTimerDelay.ten.handAngleDegrees, 240)
    }

    func test_gate_videoRecordingBypassesTimer() {
        XCTAssertTrue(SelfTimerShutterGate.ignoresTimer(
            isRecordingVideo: true, action: .toggleVideoRecording))
        XCTAssertFalse(SelfTimerShutterGate.ignoresTimer(
            isRecordingVideo: false, action: .toggleVideoRecording))
        XCTAssertFalse(SelfTimerShutterGate.ignoresTimer(
            isRecordingVideo: true, action: .takeStill))
    }

    func test_gate_shouldStartCountdownOnlyWhenArmedAndIdle() {
        XCTAssertTrue(SelfTimerShutterGate.shouldStartCountdown(
            delay: .three, isCountingDown: false))
        XCTAssertFalse(SelfTimerShutterGate.shouldStartCountdown(
            delay: .off, isCountingDown: false))
        XCTAssertFalse(SelfTimerShutterGate.shouldStartCountdown(
            delay: .five, isCountingDown: true))
    }

    // MARK: - ViewfinderModel shutter gate

    @MainActor
    func test_shutterPressed_off_firesImmediately() {
        let feedback = RecordingShutterFeedback()
        let model = ViewfinderModel(store: tempStore(), shutterFeedback: feedback)
        model.captureMode = .photo
        model.selfTimerDelay = .off

        model.shutterPressed()

        XCTAssertFalse(model.isSelfTimerCountingDown)
        XCTAssertEqual(feedback.count, 1, "off delay must take the still immediately")
        XCTAssertEqual(model.selfTimerDelay, .off)
    }

    @MainActor
    func test_shutterPressed_armed_startsCountdownWithoutCapture() {
        let feedback = RecordingShutterFeedback()
        let model = ViewfinderModel(store: tempStore(), shutterFeedback: feedback)
        model.captureMode = .photo
        model.selfTimerDelay = .three

        model.shutterPressed()

        XCTAssertTrue(model.isSelfTimerCountingDown)
        XCTAssertEqual(model.selfTimerCountdownRemaining, 3)
        XCTAssertEqual(feedback.count, 0, "armed shutter must not capture until countdown ends")
        XCTAssertEqual(model.selfTimerDelay, .three, "armed delay stays until fire or manual Off")
    }

    @MainActor
    func test_countdown_fire_resetsDelayToOff() {
        let feedback = RecordingShutterFeedback()
        let model = ViewfinderModel(store: tempStore(), shutterFeedback: feedback)
        model.captureMode = .photo
        model.selfTimerDelay = .three
        model.shutterPressed()

        model.advanceSelfTimerCountdown()
        XCTAssertEqual(model.selfTimerCountdownRemaining, 2)
        XCTAssertEqual(feedback.count, 0)
        model.advanceSelfTimerCountdown()
        XCTAssertEqual(model.selfTimerCountdownRemaining, 1)
        model.advanceSelfTimerCountdown()

        XCTAssertFalse(model.isSelfTimerCountingDown)
        XCTAssertEqual(model.selfTimerCountdownRemaining, 0)
        XCTAssertEqual(feedback.count, 1, "still must fire once at countdown 0")
        XCTAssertEqual(model.selfTimerDelay, .off, "successful fire resets delay to 0s")
    }

    @MainActor
    func test_cancelCountdown_keepsArmedDelay() {
        let feedback = RecordingShutterFeedback()
        let model = ViewfinderModel(store: tempStore(), shutterFeedback: feedback)
        model.captureMode = .photo
        model.selfTimerDelay = .ten
        model.shutterPressed()
        XCTAssertTrue(model.isSelfTimerCountingDown)

        model.cancelSelfTimerCountdown()

        XCTAssertFalse(model.isSelfTimerCountingDown)
        XCTAssertEqual(model.selfTimerCountdownRemaining, 0)
        XCTAssertEqual(model.selfTimerDelay, .ten, "cancel must keep the armed delay")
        XCTAssertEqual(feedback.count, 0, "cancel must not capture")
    }

    @MainActor
    func test_shutterDuringCountdown_isInert() {
        let feedback = RecordingShutterFeedback()
        let model = ViewfinderModel(store: tempStore(), shutterFeedback: feedback)
        model.captureMode = .photo
        model.selfTimerDelay = .five
        model.shutterPressed()
        XCTAssertEqual(model.selfTimerCountdownRemaining, 5)

        model.shutterPressed()
        model.shutterPressed()

        XCTAssertTrue(model.isSelfTimerCountingDown)
        XCTAssertEqual(model.selfTimerCountdownRemaining, 5, "re-press must not restart or tick the countdown")
        XCTAssertEqual(feedback.count, 0)
    }

    @MainActor
    func test_videoRecording_stopIgnoresTimer() {
        let model = ViewfinderModel(store: tempStore())
        model.captureMode = .video
        model.recordVideo()
        XCTAssertTrue(model.isRecordingVideo)
        model.selfTimerDelay = .ten

        model.shutterPressed()

        XCTAssertFalse(model.isRecordingVideo, "stop must be immediate while recording")
        XCTAssertFalse(model.isSelfTimerCountingDown, "timer must not run on video stop")
        XCTAssertEqual(model.selfTimerDelay, .ten, "stop does not consume/reset the armed delay")
    }

    @MainActor
    func test_videoArmed_countdownStartsRecordingThenResets() {
        let model = ViewfinderModel(store: tempStore())
        model.captureMode = .video
        model.selfTimerDelay = .three
        XCTAssertFalse(model.isRecordingVideo)

        model.shutterPressed()
        XCTAssertTrue(model.isSelfTimerCountingDown)
        XCTAssertFalse(model.isRecordingVideo)

        model.advanceSelfTimerCountdown()
        model.advanceSelfTimerCountdown()
        model.advanceSelfTimerCountdown()

        XCTAssertTrue(model.isRecordingVideo, "countdown 0 must start video recording")
        XCTAssertEqual(model.selfTimerDelay, .off)
        XCTAssertFalse(model.isSelfTimerCountingDown)

        model.stopVideoRecording()
    }

    @MainActor
    func test_setDelay_whileCounting_isIgnored() {
        let model = ViewfinderModel(store: tempStore())
        model.selfTimerDelay = .five
        model.shutterPressed()
        model.setSelfTimerDelay(.off)
        XCTAssertEqual(model.selfTimerDelay, .five, "FT delay changes are blocked mid-countdown")
        model.cancelSelfTimerCountdown()
        model.setSelfTimerDelay(.off)
        XCTAssertEqual(model.selfTimerDelay, .off)
    }

    @MainActor
    func test_flipCamera_cancelsCountdown_keepsDelay() {
        let model = ViewfinderModel(store: tempStore())
        model.selfTimerDelay = .three
        model.shutterPressed()
        XCTAssertTrue(model.isSelfTimerCountingDown)

        model.flipCamera()

        XCTAssertFalse(model.isSelfTimerCountingDown)
        XCTAssertEqual(model.selfTimerDelay, .three)
    }

    // MARK: - helpers

    private func tempStore() -> RosterStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return RosterStore(fileURL: url)
    }
}
