import XCTest
import CoreGraphics
@testable import MyClick

/// The device-gated brush plumbing's PURE math: the view→normalised coordinate projection the overlay
/// relies on, and the ROI crop the scoped person-segmentation runs on. The visual feel + positive
/// segmentation are judged on the iPhone; this proves the projection and clamping off-device.
final class PersonBrushGeometryTests: XCTestCase {

    // MARK: PersonBrushCoordinateMap (view → normalised image point)

    func test_aspectFitFrame_letterboxesAWideImageInASquareBox() {
        // A 200x100 image fitted into a 100x100 box → scale 0.5 → 100x50, centred vertically.
        let f = PersonBrushCoordinateMap.aspectFitFrame(imageSize: CGSize(width: 200, height: 100),
                                                        in: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(f, CGRect(x: 0, y: 25, width: 100, height: 50))
    }

    func test_aspectFitFrame_nullForDegenerateInputs() {
        XCTAssertTrue(PersonBrushCoordinateMap.aspectFitFrame(
            imageSize: .zero, in: CGRect(x: 0, y: 0, width: 10, height: 10)).isNull)
    }

    func test_normalizedPoint_mapsInsideTheFittedFrame() {
        let frame = CGRect(x: 0, y: 25, width: 100, height: 50)
        let map = PersonBrushCoordinateMap(fitFrame: frame)   // zoom 1, no pan (fit-only convenience)
        // The frame's centre → (0.5, 0.5); a corner → (0,0) / (1,1).
        XCTAssertEqual(map.normalizedPoint(fromView: CGPoint(x: 50, y: 50)), CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(map.normalizedPoint(fromView: CGPoint(x: 0, y: 25)), CGPoint(x: 0, y: 0))
        XCTAssertEqual(map.normalizedPoint(fromView: CGPoint(x: 100, y: 75)), CGPoint(x: 1, y: 1))
    }

    func test_normalizedPoint_nilOnTheLetterbox() {
        let map = PersonBrushCoordinateMap(fitFrame: CGRect(x: 0, y: 25, width: 100, height: 50))
        // y=10 is above the fitted photo (in the top letterbox bar) → paints nothing.
        XCTAssertNil(map.normalizedPoint(fromView: CGPoint(x: 50, y: 10)))
    }

    // MARK: PersonBrushCoordinateMap under ZOOM + PAN (item 1 — brushing while zoomed in)

    /// The core requirement: with the photo zoomed 2x around the CENTRE and no pan, a touch at the aperture
    /// centre still maps to the image centre (the anchor is a fixed point of the scale), and a touch that is
    /// half the fit extent away from centre — now that the photo is 2x — maps to a QUARTER of the way out in
    /// image space (the inverse of the 2x magnify). Proven purely, off-device.
    func test_normalizedPoint_foldsInZoomAroundCentre() throws {
        // A square 100x100 image fits a 100x100 aperture exactly (fit == aperture).
        let fit = CGRect(x: 0, y: 0, width: 100, height: 100)
        let map = PersonBrushCoordinateMap(fitFrame: fit, aperture: CGSize(width: 100, height: 100),
                                           zoom: 2, pan: .zero, anchor: CGPoint(x: 0.5, y: 0.5))
        // The centre (the anchor) is a fixed point of the scale → still the image centre.
        XCTAssertEqual(map.normalizedPoint(fromView: CGPoint(x: 50, y: 50)), CGPoint(x: 0.5, y: 0.5))
        // 25pt right of the anchor, at 2x, un-scales to 12.5pt in image space → 0.5 + 12.5/100 = 0.625.
        let right = try XCTUnwrap(map.normalizedPoint(fromView: CGPoint(x: 75, y: 50)))
        XCTAssertEqual(right.x, 0.625, accuracy: 0.0001)
        XCTAssertEqual(right.y, 0.5, accuracy: 0.0001)
    }

    /// Zoom AND pan together: the forward transform (draw) and the inverse (paint) are exact inverses, so a
    /// normalised point pushed forward through zoom+pan and read back must round-trip to itself. This is the
    /// guarantee that a painted stroke and the resolved mask agree at any zoom/pan.
    func test_zoomAndPan_roundTripsForwardAndInverse() throws {
        let fit = CGRect(x: 10, y: 20, width: 180, height: 90)  // a letterboxed photo inside a 200x150 aperture
        let map = PersonBrushCoordinateMap(fitFrame: fit, aperture: CGSize(width: 200, height: 150),
                                           zoom: 3.5, pan: CGSize(width: -40, height: 22),
                                           anchor: CGPoint(x: 0.3, y: 0.7))
        for np in [CGPoint(x: 0.2, y: 0.4), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.85, y: 0.15)] {
            let viewPt = map.viewPoint(fromNormalized: np)
            let back = try XCTUnwrap(map.normalizedPoint(fromView: viewPt))
            XCTAssertEqual(back.x, np.x, accuracy: 0.0001, "x must round-trip through zoom+pan")
            XCTAssertEqual(back.y, np.y, accuracy: 0.0001, "y must round-trip through zoom+pan")
        }
    }

    /// A pan shifts where the photo sits, so a touch that WAS on the photo at fit can fall onto the letterbox
    /// once the content is dragged — the inverse honours the offset. Here at zoom 1 a downward pan of 30 moves
    /// the whole photo down; a touch at the old top edge now sits above it → nil.
    func test_pan_shiftsTheMappedRegion() throws {
        let fit = CGRect(x: 0, y: 0, width: 100, height: 100)
        let map = PersonBrushCoordinateMap(fitFrame: fit, aperture: CGSize(width: 100, height: 100),
                                           zoom: 1, pan: CGSize(width: 0, height: 30))
        // (50, 10) after undoing the +30 pan lands at (50, -20) → above the photo → nil.
        XCTAssertNil(map.normalizedPoint(fromView: CGPoint(x: 50, y: 10)))
        // (50, 40) undoes to (50, 10) → inside, normalised y = 0.1.
        let inside = try XCTUnwrap(map.normalizedPoint(fromView: CGPoint(x: 50, y: 40)))
        XCTAssertEqual(inside.y, 0.1, accuracy: 0.0001)
    }

    // MARK: PersonInstanceMasker.scopedCrop (the ROI crop for scoped segmentation)

    func test_scopedCrop_padsAndClampsToImage() {
        let roi = CGRect(x: 40, y: 40, width: 20, height: 20)
        let crop = PersonInstanceMasker.scopedCrop(roi: roi,
                                                   imageSize: CGSize(width: 100, height: 100),
                                                   paddingFraction: 0.5)
        // pad = 20 * 0.5 = 10 → inset to (30,30,40,40), inside the image.
        XCTAssertEqual(crop, CGRect(x: 30, y: 30, width: 40, height: 40))
    }

    func test_scopedCrop_clampsAtTheImageEdge() {
        // ROI at the corner; pad = 40 * 0.5 = 20 → inset to (-20,-20,80,80) → clamp to (0,0,60,60), which
        // clears the 32px min side.
        let roi = CGRect(x: 0, y: 0, width: 40, height: 40)
        let crop = PersonInstanceMasker.scopedCrop(roi: roi,
                                                   imageSize: CGSize(width: 100, height: 100),
                                                   paddingFraction: 0.5)
        XCTAssertNotNil(crop)
        XCTAssertEqual(crop!.minX, 0)     // padded past the left edge → clamps to 0
        XCTAssertEqual(crop!.minY, 0)
        XCTAssertEqual(crop!, CGRect(x: 0, y: 0, width: 60, height: 60))
    }

    func test_scopedCrop_nilForTooSmallOrOffImageROI() {
        // A ROI wholly off the image yields no overlap → nil (fail-closed).
        XCTAssertNil(PersonInstanceMasker.scopedCrop(roi: CGRect(x: 500, y: 500, width: 10, height: 10),
                                                     imageSize: CGSize(width: 100, height: 100)))
        // A ROI whose padded crop is under the min segmentable side → nil.
        XCTAssertNil(PersonInstanceMasker.scopedCrop(roi: CGRect(x: 10, y: 10, width: 4, height: 4),
                                                     imageSize: CGSize(width: 100, height: 100),
                                                     paddingFraction: 0, minSide: 32))
    }
}
