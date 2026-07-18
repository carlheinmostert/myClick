import XCTest
@testable import MyClick

final class RingNavShellVisibilityTests: XCTestCase {
    func test_cameraPeanutsAppearOnlyOnPortraitCamera() {
        XCTAssertTrue(RingCameraPeanutVisibility.isVisible(
            onCamera: true, orientation: .portrait))
        XCTAssertFalse(RingCameraPeanutVisibility.isVisible(
            onCamera: true, orientation: .landscapeLeft))
        XCTAssertFalse(RingCameraPeanutVisibility.isVisible(
            onCamera: true, orientation: .landscapeRight))
        XCTAssertFalse(RingCameraPeanutVisibility.isVisible(
            onCamera: false, orientation: .portrait))
    }

    // MARK: - Camera freeze

    /// At REST on a heavy overlay the surface covers the camera edge to edge, so the freeze layer must NOT
    /// rebuild a full-screen `Image` from the live camera frame underneath it. Light Table was exempted when
    /// the freeze landed; the Stream was overlooked and kept painting a hidden copy of every published frame.
    func test_freezeFrameIsSkippedAtRestOnAHeavyOverlaySurface() {
        // Stream and Light Table are indistinguishable to this predicate — both cover the camera at rest.
        XCTAssertFalse(RingCameraFreezeVisibility.showsLiveFrame(
            surfaceCoversCamera: true, dragTranslation: 0))
    }

    /// Mid-drag the incoming surface is only PARTLY on screen, so the collapsing camera base is exposed
    /// beside it and the freeze is exactly what covers it. This is the term the at-rest fix must preserve.
    func test_freezeFrameIsPaintedMidDragOffAHeavyOverlaySurface() {
        XCTAssertTrue(RingCameraFreezeVisibility.showsLiveFrame(
            surfaceCoversCamera: true, dragTranslation: -120))
        XCTAssertTrue(RingCameraFreezeVisibility.showsLiveFrame(
            surfaceCoversCamera: true, dragTranslation: 120))
    }

    /// Dragging OFF the camera: the camera is still the resting surface while an overlay slides in over it,
    /// and the freeze covers the collapsing base for the whole of that cross-fade.
    func test_freezeFrameIsPaintedMidDragOffTheCamera() {
        XCTAssertTrue(RingCameraFreezeVisibility.showsLiveFrame(
            surfaceCoversCamera: false, dragTranslation: 40))
        XCTAssertTrue(RingCameraFreezeVisibility.showsLiveFrame(
            surfaceCoversCamera: false, dragTranslation: -40))
    }
}
