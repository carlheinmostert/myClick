import XCTest
@testable import MyClick

final class ZoomFactorChromeTests: XCTestCase {
    func test_tone_priority_digital_wins() {
        XCTAssertEqual(
            ZoomFactorChrome.tone(isDigital: true, isOnOpticalStop: true),
            .digital)
        XCTAssertEqual(
            ZoomFactorChrome.tone(isDigital: true, isOnOpticalStop: false),
            .digital)
    }

    func test_tone_optical_then_between() {
        XCTAssertEqual(
            ZoomFactorChrome.tone(isDigital: false, isOnOpticalStop: true),
            .opticalStop)
        XCTAssertEqual(
            ZoomFactorChrome.tone(isDigital: false, isOnOpticalStop: false),
            .between)
    }

    func test_format_capsule_one_decimal() {
        XCTAssertEqual(ZoomFactorChrome.formatCapsule(1), "1.0×")
        XCTAssertEqual(ZoomFactorChrome.formatCapsule(2.4), "2.4×")
        XCTAssertEqual(ZoomFactorChrome.formatCapsule(0.5), "0.5×")
    }

    func test_format_shutter_compact() {
        XCTAssertEqual(ZoomFactorChrome.formatShutter(1), "1×")
        XCTAssertEqual(ZoomFactorChrome.formatShutter(2.4), "2.4×")
        XCTAssertEqual(ZoomFactorChrome.formatShutter(10), "10×")
        XCTAssertEqual(ZoomFactorChrome.formatShutter(0.5), "0.5×")
    }
}
