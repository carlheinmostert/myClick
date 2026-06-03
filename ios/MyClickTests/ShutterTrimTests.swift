import XCTest
import SwiftUI
@testable import MyClick

/// Geometry contract for the coral shutter trim (FIX 1). The trim must be ONE continuous contour
/// that rides on the shutter's TOP: flat lines in from both screen edges meeting an arc that bulges
/// UP over the button, with no gap at the joins and NO part of the path crossing the button's
/// equator (`center.y`).
final class ShutterTrimTests: XCTestCase {
    private let center = CGPoint(x: 200, y: 600)
    private let radius: CGFloat = 36
    private let gap: CGFloat = 6
    private let capHalfAngle: CGFloat = 62
    private let rect = CGRect(x: 0, y: 0, width: 400, height: 800)

    private func makePath() -> Path {
        ShutterTrim(center: center, radius: radius, gap: gap, capHalfAngle: capHalfAngle).path(in: rect)
    }

    /// The whole contour stays ABOVE the button's equator: its lowest point (largest y) is the flat
    /// line height, which is strictly above `center.y`. Nothing reaches or crosses the button centre.
    func test_pathNeverCrossesButtonEquator() {
        let ringR = radius + gap
        let flatY = center.y - ringR * cos(capHalfAngle * .pi / 180)
        let bounds = makePath().boundingRect
        // Lowest point of the path is the flat line; it must be above the equator.
        XCTAssertLessThan(flatY, center.y, "flatY must sit above the button centre")
        XCTAssertLessThanOrEqual(bounds.maxY, flatY + 0.5, "no path point may descend below the flat line")
        XCTAssertLessThan(bounds.maxY, center.y, "the contour must never reach the button equator")
    }

    /// The arc bulges UP: the path's topmost point (smallest y) is at the ring's apex,
    /// center.y - ringR, well above the flat line — proving the sweep goes over the top, not under.
    func test_arcBulgesUp() {
        let ringR = radius + gap
        let apexY = center.y - ringR
        let flatY = center.y - ringR * cos(capHalfAngle * .pi / 180)
        let bounds = makePath().boundingRect
        XCTAssertEqual(bounds.minY, apexY, accuracy: 0.75, "arc top should reach the ring apex above the flats")
        XCTAssertLessThan(bounds.minY, flatY, "the arc must rise above the flat lines (bulge up)")
    }

    /// The contour spans the full screen width: it runs from the left edge to the right edge.
    func test_pathSpansScreenWidth() {
        let bounds = makePath().boundingRect
        XCTAssertEqual(bounds.minX, rect.minX, accuracy: 0.5)
        XCTAssertEqual(bounds.maxX, rect.maxX, accuracy: 0.5)
    }

    /// Single continuous contour: the flat-line endpoints coincide with the arc endpoints (no gap),
    /// so the path is one unbroken subpath. We verify by walking the elements and confirming the only
    /// `move` is the very first one (every subsequent element continues the same subpath).
    func test_singleContinuousSubpath() {
        var moveCount = 0
        makePath().forEach { element in
            if case .move = element { moveCount += 1 }
        }
        XCTAssertEqual(moveCount, 1, "the trim must be one continuous path with a single move(to:)")
    }

    // MARK: - targetFlatY derivation (FIX 1)

    /// When a target seam y is supplied ABOVE the shutter equator, the flat line lands EXACTLY on it
    /// (the cap half-angle is derived so the arc meets the flats at that y), and the contour is still
    /// a valid up-bulging cap that never crosses the equator.
    func test_targetFlatY_flatsLandOnTheSeam() {
        let ringR = radius + gap
        let seam = center.y - 30          // 30pt above the shutter centre, well within the ring reach
        let shape = ShutterTrim(center: center, radius: radius, gap: gap, targetFlatY: seam)
        let bounds = shape.path(in: rect).boundingRect
        // The lowest point of the contour (the flats) sits on the requested seam.
        XCTAssertEqual(bounds.maxY, seam, accuracy: 0.5, "flat line must ride on the target seam y")
        XCTAssertLessThan(bounds.maxY, center.y, "the contour must still stay above the button equator")
        // Arc still bulges up to the ring apex above the seam.
        XCTAssertEqual(bounds.minY, center.y - ringR, accuracy: 0.75, "arc must reach the ring apex")
        XCTAssertLessThan(bounds.minY, seam, "the arc must rise above the seam (bulge up)")
    }

    /// The derived cap matches the closed form `acos((center.y - flatY)/ringR)`.
    func test_targetFlatY_derivesExpectedCapAngle() {
        let ringR = radius + gap
        let seam = center.y - 30
        let shape = ShutterTrim(center: center, radius: radius, gap: gap, targetFlatY: seam)
        let expected = acos((center.y - seam) / ringR) * 180 / .pi
        XCTAssertEqual(shape.effectiveCapHalfAngleDegrees(ringR: ringR), expected, accuracy: 0.001)
    }

    /// A seam AT or BELOW the shutter equator is rejected: the trim falls back to its tunable
    /// `capHalfAngle`, keeping the contour a valid cap above the button (never crossing the equator).
    func test_targetFlatY_belowEquatorFallsBackToCapHalfAngle() {
        let ringR = radius + gap
        let belowSeam = center.y + 20     // BELOW the equator — invalid
        let shape = ShutterTrim(center: center, radius: radius, gap: gap,
                                capHalfAngle: capHalfAngle, targetFlatY: belowSeam)
        XCTAssertEqual(shape.effectiveCapHalfAngleDegrees(ringR: ringR), capHalfAngle, accuracy: 0.001,
                       "an at/below-equator seam must fall back to the tunable cap angle")
        // And the rendered contour still never crosses the equator.
        XCTAssertLessThan(shape.path(in: rect).boundingRect.maxY, center.y)
    }

    /// A seam the ring can't reach (further above the apex than ringR) is rejected and falls back too,
    /// so the cap can never invert.
    func test_targetFlatY_beyondRingReachFallsBack() {
        let ringR = radius + gap
        let tooHigh = center.y - (ringR + 50)   // above the apex — unreachable
        let shape = ShutterTrim(center: center, radius: radius, gap: gap,
                                capHalfAngle: capHalfAngle, targetFlatY: tooHigh)
        XCTAssertEqual(shape.effectiveCapHalfAngleDegrees(ringR: ringR), capHalfAngle, accuracy: 0.001)
    }
}
