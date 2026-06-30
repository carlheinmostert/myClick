import XCTest
import CoreGraphics
@testable import MyClick

/// The pure three-rung loupe zoom model (#17): the discrete scales, the nearest-rung snap law, and the
/// double-tap cycle. All pinned with no SwiftUI host — the loupe gestures, the single-active indicator, and a
/// test all read the same three scales and the same snap rule.
final class LoupeZoomLevelTests: XCTestCase {

    private let fit: CGFloat = 1
    private let maxZoom: CGFloat = 8

    // MARK: scales

    func test_threeLevels_inLadderOrder() {
        // Exactly three rungs, fit < medium < max, raw values the monotonic ladder.
        XCTAssertEqual(LoupeZoomLevel.allCases.count, 3)
        XCTAssertEqual(LoupeZoomLevel.fit.rawValue, 0)
        XCTAssertEqual(LoupeZoomLevel.medium.rawValue, 1)
        XCTAssertEqual(LoupeZoomLevel.max.rawValue, 2)
    }

    func test_fitAndMax_mapToTheirEndpoints() {
        XCTAssertEqual(LoupeZoomLevel.fit.scale(fitZoom: fit, maxZoom: maxZoom), fit, accuracy: 0.0001)
        XCTAssertEqual(LoupeZoomLevel.max.scale(fitZoom: fit, maxZoom: maxZoom), maxZoom, accuracy: 0.0001)
    }

    func test_medium_isTheGeometricMidpoint() {
        // sqrt(1 * 8) ~= 2.828 — a perceptually even step on the multiplicative zoom axis.
        XCTAssertEqual(LoupeZoomLevel.medium.scale(fitZoom: fit, maxZoom: maxZoom),
                       (fit * maxZoom).squareRoot(), accuracy: 0.0001)
        XCTAssertGreaterThan(LoupeZoomLevel.medium.scale(fitZoom: fit, maxZoom: maxZoom), fit)
        XCTAssertLessThan(LoupeZoomLevel.medium.scale(fitZoom: fit, maxZoom: maxZoom), maxZoom)
    }

    // MARK: nearest-rung snap (the pinch settles to the closest of the three)

    func test_nearest_snapsToTheClosestRung() {
        XCTAssertEqual(LoupeZoomLevel.nearest(to: 1.0, fitZoom: fit, maxZoom: maxZoom), .fit)
        XCTAssertEqual(LoupeZoomLevel.nearest(to: 1.05, fitZoom: fit, maxZoom: maxZoom), .fit)
        XCTAssertEqual(LoupeZoomLevel.nearest(to: 2.8, fitZoom: fit, maxZoom: maxZoom), .medium)
        XCTAssertEqual(LoupeZoomLevel.nearest(to: 5.0, fitZoom: fit, maxZoom: maxZoom), .max)
        XCTAssertEqual(LoupeZoomLevel.nearest(to: 8.0, fitZoom: fit, maxZoom: maxZoom), .max)
    }

    func test_nearest_isMeasuredOnTheLogAxis() {
        // The midpoint scale itself snaps to medium (it is exactly on that rung).
        let mid = LoupeZoomLevel.medium.scale(fitZoom: fit, maxZoom: maxZoom)
        XCTAssertEqual(LoupeZoomLevel.nearest(to: mid, fitZoom: fit, maxZoom: maxZoom), .medium)
        // Just below the geometric mean of fit & medium snaps DOWN to fit; just above snaps UP to medium.
        let fitMedBoundary = (fit * mid).squareRoot()
        XCTAssertEqual(LoupeZoomLevel.nearest(to: fitMedBoundary * 0.98, fitZoom: fit, maxZoom: maxZoom), .fit)
        XCTAssertEqual(LoupeZoomLevel.nearest(to: fitMedBoundary * 1.02, fitZoom: fit, maxZoom: maxZoom), .medium)
    }

    func test_nearest_degenerateInputs_clampToFit() {
        XCTAssertEqual(LoupeZoomLevel.nearest(to: 0, fitZoom: fit, maxZoom: maxZoom), .fit)
        XCTAssertEqual(LoupeZoomLevel.nearest(to: -1, fitZoom: fit, maxZoom: maxZoom), .fit)
        XCTAssertEqual(LoupeZoomLevel.nearest(to: 2, fitZoom: 1, maxZoom: 1), .fit)   // no valid ladder
    }

    // MARK: the double-tap cycle (one rung deeper, wrapping max -> fit)

    func test_next_cyclesAndWraps() {
        XCTAssertEqual(LoupeZoomLevel.fit.next, .medium)
        XCTAssertEqual(LoupeZoomLevel.medium.next, .max)
        XCTAssertEqual(LoupeZoomLevel.max.next, .fit)   // wraps back to fit
    }
}
