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

    func test_cameraPeanutsHideWhileFocusChromeUp() {
        XCTAssertFalse(RingCameraPeanutVisibility.isVisible(
            onCamera: true, orientation: .portrait, focusChromeActive: true))
        XCTAssertTrue(RingCameraPeanutVisibility.isVisible(
            onCamera: true, orientation: .portrait, focusChromeActive: false))
    }

    /// AN-T1: a deferred LT-open `stop()` must not apply after the user has already left LT —
    /// otherwise it races a camera `start()` and wedges the viewfinder on a busy spinner.
    func test_deferredLightTableStop_onlyWhileStillOnLightTable() {
        XCTAssertTrue(DeferredLightTableCameraStop.shouldApply(stillOnLightTable: true))
        XCTAssertFalse(DeferredLightTableCameraStop.shouldApply(stillOnLightTable: false))
    }
}
