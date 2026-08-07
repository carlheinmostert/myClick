import XCTest
@testable import MyClick

/// Mode → shutter routing (#666 / #669). Live must NOT share Video's start/stop action.
final class CaptureModeRoutingTests: XCTestCase {

    func test_photo_takesStill() {
        XCTAssertEqual(CaptureModeRouting.shutterAction(forModeRawValue: "photo"), .takeStill)
    }

    func test_video_togglesRecording() {
        XCTAssertEqual(CaptureModeRouting.shutterAction(forModeRawValue: "video"),
                       .toggleVideoRecording)
    }

    func test_live_capturesLivePhoto_notVideoToggle() {
        XCTAssertEqual(CaptureModeRouting.shutterAction(forModeRawValue: "live"),
                       .captureLivePhoto)
        XCTAssertNotEqual(CaptureModeRouting.shutterAction(forModeRawValue: "live"),
                          .toggleVideoRecording)
    }

    func test_unknown_failsClosedToStill() {
        XCTAssertEqual(CaptureModeRouting.shutterAction(forModeRawValue: "cinematic"), .takeStill)
        XCTAssertEqual(CaptureModeRouting.shutterAction(forModeRawValue: ""), .takeStill)
    }

    func test_onlyLive_sealsAsLivePhoto() {
        XCTAssertTrue(CaptureModeRouting.sealsAsLivePhoto(modeRawValue: "live"))
        XCTAssertFalse(CaptureModeRouting.sealsAsLivePhoto(modeRawValue: "video"))
        XCTAssertFalse(CaptureModeRouting.sealsAsLivePhoto(modeRawValue: "photo"))
    }

    func test_onlyVideo_allowsHoldToRecord() {
        XCTAssertTrue(CaptureModeRouting.allowsHoldToRecord(modeRawValue: "video"))
        XCTAssertFalse(CaptureModeRouting.allowsHoldToRecord(modeRawValue: "live"),
                       "Live is single-press auto-stop — hold-to-record would feel like Video")
        XCTAssertFalse(CaptureModeRouting.allowsHoldToRecord(modeRawValue: "photo"))
    }

    func test_livePhotoDuration_isAboutOneAndAHalfSeconds() {
        // PROTOCOL §8.13 — Live Photo ≈ 1.5 s movie paired with a still.
        XCTAssertEqual(CaptureModeRouting.livePhotoDuration, 1.5, accuracy: 0.01)
    }

    func test_onlyVideo_showsRecordingElapsedTimer() {
        XCTAssertTrue(CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: "video"))
        XCTAssertFalse(CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: "live"))
        XCTAssertFalse(CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: "photo"))
    }

    func test_onlyVideo_showsRecordingStopAffordance() {
        XCTAssertTrue(CaptureModeRouting.showsRecordingStopAffordance(modeRawValue: "video"))
        XCTAssertFalse(CaptureModeRouting.showsRecordingStopAffordance(modeRawValue: "live"))
        XCTAssertFalse(CaptureModeRouting.showsRecordingStopAffordance(modeRawValue: "photo"))
    }

    func test_onlyVideo_playsRecordingCues() {
        XCTAssertTrue(CaptureModeRouting.playsRecordingCues(modeRawValue: "video"))
        XCTAssertFalse(CaptureModeRouting.playsRecordingCues(modeRawValue: "live"))
        XCTAssertFalse(CaptureModeRouting.playsRecordingCues(modeRawValue: "photo"))
    }

    /// A40 — only the modes that can record sound may claim a record-capable audio session. Photo holding
    /// `.playAndRecord` (no `.mixWithOthers`) stopped the photographer's music for a capture that could never
    /// use it. The full behaviour is pinned in `MicSessionModeGateTests`; this is the pure map.
    func test_onlyVideoAndLive_claimTheMicrophoneSession() {
        XCTAssertTrue(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: "video"))
        XCTAssertTrue(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: "live"))
        XCTAssertFalse(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: "photo"))
        XCTAssertFalse(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: "cinematic"),
                       "fail closed — an unknown mode gets the polite, non-interrupting posture")
    }

    func test_livePhoto_doesNotIncludeMomentBeforeShutter_withoutPreRoll() {
        XCTAssertFalse(CaptureModeRouting.livePhotoIncludesMomentBeforeShutter)
    }

    func test_captureModeRawValues_matchRoutingKeys() {
        XCTAssertEqual(CaptureMode.photo.rawValue, "photo")
        XCTAssertEqual(CaptureMode.video.rawValue, "video")
        XCTAssertEqual(CaptureMode.live.rawValue, "live")
        for mode in CaptureMode.allCases {
            _ = CaptureModeRouting.shutterAction(forModeRawValue: mode.rawValue)
        }
    }
}
