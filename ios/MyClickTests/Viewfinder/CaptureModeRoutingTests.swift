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
        // ORTU build 1542 item 5: Live auto-stops — a ticking timer feels like "you must pause".
        XCTAssertTrue(CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: "video"))
        XCTAssertFalse(CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: "live"))
        XCTAssertFalse(CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: "photo"))
    }

    func test_onlyVideo_showsRecordingStopAffordance() {
        XCTAssertTrue(CaptureModeRouting.showsRecordingStopAffordance(modeRawValue: "video"))
        XCTAssertFalse(CaptureModeRouting.showsRecordingStopAffordance(modeRawValue: "live"),
                       "Live keeps a still-like shutter while the short clip runs")
        XCTAssertFalse(CaptureModeRouting.showsRecordingStopAffordance(modeRawValue: "photo"))
    }

    func test_livePhoto_doesNotYetIncludeMomentBeforeShutter() {
        // Honest gap until CameraSession grows a rolling pre-shutter movie buffer.
        XCTAssertFalse(CaptureModeRouting.livePhotoIncludesMomentBeforeShutter)
    }

    func test_stubRawValues_matchRoutingKeys() {
        // The TEMP CaptureModeStub raw values must stay aligned with CaptureModeRouting keys
        // so ORTU / #666 CaptureMode can share the same map.
        XCTAssertEqual(ViewfinderModel.CaptureModeStub.photo.rawValue, "photo")
        XCTAssertEqual(ViewfinderModel.CaptureModeStub.video.rawValue, "video")
        XCTAssertEqual(ViewfinderModel.CaptureModeStub.live.rawValue, "live")
        for mode in ViewfinderModel.CaptureModeStub.allCases {
            _ = CaptureModeRouting.shutterAction(forModeRawValue: mode.rawValue)
        }
    }
}
