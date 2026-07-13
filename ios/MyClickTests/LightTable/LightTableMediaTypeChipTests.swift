import XCTest
@testable import MyClick

/// X28 — Light Table media-type shutter beside the counter chip.
final class LightTableMediaTypeChipTests: XCTestCase {

    func test_forLightTableMedia_stillPhoto() {
        XCTAssertEqual(
            CaptureMode.forLightTableMedia(isVideo: false, isLivePhoto: false),
            .photo
        )
    }

    func test_forLightTableMedia_plainVideo() {
        XCTAssertEqual(
            CaptureMode.forLightTableMedia(isVideo: true, isLivePhoto: false),
            .video
        )
    }

    func test_forLightTableMedia_livePhoto_winsOverVideoFlag() {
        // Live Photo pocket frames also carry isVideo; Live must win for the concentric shutter.
        XCTAssertEqual(
            CaptureMode.forLightTableMedia(isVideo: true, isLivePhoto: true),
            .live
        )
        XCTAssertEqual(
            CaptureMode.forLightTableMedia(isVideo: false, isLivePhoto: true),
            .live
        )
    }

    func test_lightTableChipAccessibilityLabel_announcesKindAndPosition() {
        XCTAssertEqual(
            CaptureMode.lightTableChipAccessibilityLabel(mode: .photo, frameNumber: "4 / 6"),
            "Photo, 4 of 6"
        )
        XCTAssertEqual(
            CaptureMode.lightTableChipAccessibilityLabel(mode: .live, frameNumber: "4 / 6"),
            "Live Photo, 4 of 6"
        )
        XCTAssertEqual(
            CaptureMode.lightTableChipAccessibilityLabel(mode: .video, frameNumber: "1 / 3"),
            "Video, 1 of 3"
        )
    }
}
