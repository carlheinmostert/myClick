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
}
