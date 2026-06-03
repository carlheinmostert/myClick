// MyClickTests/ReviewGeometryTests.swift
import XCTest
import CoreGraphics
@testable import MyClick

/// Tests for the ReviewGeometry helpers that survive the build-42 UIScrollView re-architecture:
/// `faceOverlayRect` and `fittedImageBottomY` (still used by the viewfinder's overlay + shutter trim)
/// and `manualHandleRow` (still used by the review manual-ellipse handle row). The old SwiftUI
/// zoom/pan helpers (`fitPoint`, `clampPan`, `imagePoint(fromDisplayPoint:)`,
/// `imageRect(fromDisplayRect:)`, `faceIndex`) were removed with the hand-rolled card transform; the
/// native scroll surface's image<->card mapping is covered by `ScrollTransformTests`.
final class ReviewGeometryTests: XCTestCase {
    // 100x200 image shown scaledToFit in a 100x100 box -> scale 0.5, drawn 50x100, x-offset 25.
    func test_faceOverlayRect_centersAndScales() {
        let r = faceOverlayRect(faceRect: CGRect(x: 0, y: 0, width: 20, height: 20),
                                imageSize: CGSize(width: 100, height: 200),
                                in: CGSize(width: 100, height: 100))
        XCTAssertEqual(r.minX, 25, accuracy: 0.001)   // letterbox offset
        XCTAssertEqual(r.minY, 0, accuracy: 0.001)
        XCTAssertEqual(r.width, 10, accuracy: 0.001)  // 20 * 0.5
    }

    // MARK: - fittedImageBottomY(imageSize:in:) — the live viewport's bottom seam (FIX 1)

    func test_fittedImageBottomY_letterboxedPortraitInSquare() {
        // 100x200 image scaledToFit in 100x100 -> scale 0.5, drawnH 100, fills the box vertically,
        // so the bottom edge is at y = 100 (no vertical letterbox).
        let y = fittedImageBottomY(imageSize: CGSize(width: 100, height: 200),
                                   in: CGSize(width: 100, height: 100))
        XCTAssertEqual(y, 100, accuracy: 0.001)
    }

    func test_fittedImageBottomY_pillarboxedWideImageHasVerticalLetterbox() {
        // 200x100 image scaledToFit in 100x100 -> scale 0.5, drawnH 50, centred -> offY 25,
        // bottom edge at 25 + 50 = 75 (the seam sits ABOVE the container bottom).
        let y = fittedImageBottomY(imageSize: CGSize(width: 200, height: 100),
                                   in: CGSize(width: 100, height: 100))
        XCTAssertEqual(y, 75, accuracy: 0.001)
    }

    func test_fittedImageBottomY_degenerateImageFallsBackToContainerBottom() {
        let y = fittedImageBottomY(imageSize: .zero, in: CGSize(width: 100, height: 240))
        XCTAssertEqual(y, 240, accuracy: 0.001)
    }

    // MARK: - manualHandleRow(rect:handleSize:gap:bottomGap:viewport:) — handle ROW below the ellipse

    func test_manualHandleRow_centredRowBelowTheEllipse() {
        // 100x60 ellipse centred in a roomy viewport, handle 32, gap 10, bottomGap 10.
        // step = 32 + 10 = 42; rowY = maxY(100) + bottomGap(10) + half(16) = 126.
        let rect = CGRect(x: 150, y: 40, width: 100, height: 60)   // midX 200, maxY 100
        let c = manualHandleRow(rect: rect, handleSize: 32, gap: 10, bottomGap: 10,
                                viewport: CGSize(width: 400, height: 800))
        // All three share the same y, directly below the ellipse.
        XCTAssertEqual(c.move.y, 126, accuracy: 0.001)
        XCTAssertEqual(c.resize.y, 126, accuracy: 0.001)
        XCTAssertEqual(c.delete.y, 126, accuracy: 0.001)
        XCTAssertGreaterThan(c.move.y, rect.maxY, "row sits BELOW the ellipse by default")
        // Left -> right: MOVE, RESIZE, DELETE, evenly spaced by `step` and centred on midX.
        XCTAssertEqual(c.resize.x, rect.midX, accuracy: 0.001)        // centre handle on the ellipse centre
        XCTAssertEqual(c.move.x, rect.midX - 42, accuracy: 0.001)
        XCTAssertEqual(c.delete.x, rect.midX + 42, accuracy: 0.001)
        XCTAssertLessThan(c.move.x, c.resize.x)
        XCTAssertLessThan(c.resize.x, c.delete.x)
    }

    func test_manualHandleRow_clampsRowOntoScreenAtLeftEdge() {
        // Ellipse hard against the left edge: the row would push MOVE off-screen (negative x); it must
        // shift RIGHT so the leftmost handle's near edge stays on screen (centre >= handleSize/2).
        let rect = CGRect(x: 0, y: 100, width: 20, height: 20)   // midX 10
        let c = manualHandleRow(rect: rect, handleSize: 32, gap: 10, bottomGap: 10,
                                viewport: CGSize(width: 400, height: 800))
        XCTAssertGreaterThanOrEqual(c.move.x, 16 - 0.001, "leftmost handle stays fully on screen")
        // Order preserved after the shift.
        XCTAssertLessThan(c.move.x, c.resize.x)
        XCTAssertLessThan(c.resize.x, c.delete.x)
    }

    func test_manualHandleRow_clampsRowOntoScreenAtRightEdge() {
        // Ellipse hard against the right edge: the row would push DELETE off the right; it must shift
        // LEFT so the rightmost handle's near edge stays on screen (centre <= width - handleSize/2).
        let viewport = CGSize(width: 400, height: 800)
        let rect = CGRect(x: 380, y: 100, width: 20, height: 20)   // midX 390
        let c = manualHandleRow(rect: rect, handleSize: 32, gap: 10, bottomGap: 10, viewport: viewport)
        XCTAssertLessThanOrEqual(c.delete.x, viewport.width - 16 + 0.001, "rightmost handle stays on screen")
        XCTAssertLessThan(c.move.x, c.resize.x)
        XCTAssertLessThan(c.resize.x, c.delete.x)
    }

    func test_manualHandleRow_flipsAboveWhenEllipseIsTooLow() {
        // Ellipse near the screen bottom: a below-row would clip off the bottom, so the row flips to
        // sit ABOVE the ellipse instead (the documented edge case).
        let viewport = CGSize(width: 400, height: 800)
        let rect = CGRect(x: 150, y: 760, width: 100, height: 30)   // minY 760, maxY 790, near bottom
        let c = manualHandleRow(rect: rect, handleSize: 32, gap: 10, bottomGap: 10, viewport: viewport)
        // belowY + half = 790 + 10 + 16 + 16 = 832 > 800 -> flips above.
        XCTAssertLessThan(c.move.y, rect.minY, "row flips ABOVE the ellipse when it would clip the bottom")
        XCTAssertEqual(c.move.y, c.resize.y, accuracy: 0.001)
        XCTAssertEqual(c.resize.y, c.delete.y, accuracy: 0.001)
    }
}
