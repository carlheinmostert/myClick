import XCTest
@testable import MyClick

final class SessionDepthZoomPolicyTests: XCTestCase {

    func test_keepArmed_whenSpanCollapsed_disarms() {
        // iPhone 12 dual-wide classic: depth locks zoom to a single factor.
        XCTAssertFalse(SessionDepthZoomPolicy.keepSessionDepthArmed(
            zoomSpanWithDepthArmed: 0,
            outsideDepthRangesSupported: false,
            hasContinuousDepthZoomRange: false))
    }

    func test_keepArmed_whenOutsideRangesSupported_keepsArmed() {
        XCTAssertTrue(SessionDepthZoomPolicy.keepSessionDepthArmed(
            zoomSpanWithDepthArmed: 10,
            outsideDepthRangesSupported: true,
            hasContinuousDepthZoomRange: false))
    }

    func test_keepArmed_whenContinuousDepthRange_keepsArmed() {
        XCTAssertTrue(SessionDepthZoomPolicy.keepSessionDepthArmed(
            zoomSpanWithDepthArmed: 8,
            outsideDepthRangesSupported: false,
            hasContinuousDepthZoomRange: true))
    }

    func test_keepArmed_pointLockedRanges_disarmDespiteSpan() {
        // Only discrete depth stops (e.g. 2…2) — continuous Variant G drag must win.
        XCTAssertFalse(SessionDepthZoomPolicy.keepSessionDepthArmed(
            zoomSpanWithDepthArmed: 5,
            outsideDepthRangesSupported: false,
            hasContinuousDepthZoomRange: false))
    }

    func test_keepArmed_legacyNilMetadata_keepsArmedWhenSpanUsable() {
        XCTAssertTrue(SessionDepthZoomPolicy.keepSessionDepthArmed(
            zoomSpanWithDepthArmed: 5,
            outsideDepthRangesSupported: nil,
            hasContinuousDepthZoomRange: nil))
    }

    func test_canRequestDepth_whenOutsideSupported() {
        XCTAssertTrue(SessionDepthZoomPolicy.canRequestDepthForCapture(
            currentHardwareZoom: 0.5,
            depthZoomRanges: [(2, 2)],
            outsideDepthRangesSupported: true))
    }

    func test_canRequestDepth_whenInsidePointRange() {
        XCTAssertTrue(SessionDepthZoomPolicy.canRequestDepthForCapture(
            currentHardwareZoom: 2,
            depthZoomRanges: [(2, 2), (4, 4)],
            outsideDepthRangesSupported: false))
    }

    func test_canRequestDepth_whenOutsidePointRange_refuses() {
        XCTAssertFalse(SessionDepthZoomPolicy.canRequestDepthForCapture(
            currentHardwareZoom: 1,
            depthZoomRanges: [(2, 2)],
            outsideDepthRangesSupported: false))
    }
}
