import XCTest
@testable import MyClick

final class ZoomPillVisibilityTests: XCTestCase {
    func test_visibleWhenPreferenceOnEvenIfIdle() {
        XCTAssertTrue(ZoomPillVisibility.isVisible(showZoomPill: true, isZoomGesturing: false))
    }

    func test_hiddenAtRestWhenPreferenceOff() {
        XCTAssertFalse(ZoomPillVisibility.isVisible(showZoomPill: false, isZoomGesturing: false))
    }

    func test_visibleWhileGesturingEvenWhenPreferenceOff() {
        XCTAssertTrue(ZoomPillVisibility.isVisible(showZoomPill: false, isZoomGesturing: true))
    }

    func test_visibleWhenPreferenceOnAndGesturing() {
        XCTAssertTrue(ZoomPillVisibility.isVisible(showZoomPill: true, isZoomGesturing: true))
    }

    func test_visibleDuringFocusChromeEvenWhenPreferenceOff() {
        XCTAssertTrue(ZoomPillVisibility.isVisible(
            showZoomPill: false, isZoomGesturing: false, focusChromeVisible: true))
    }
}
