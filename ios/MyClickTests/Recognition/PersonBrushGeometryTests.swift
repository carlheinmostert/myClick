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
        let map = PersonBrushCoordinateMap(imageFrameInView: frame)
        // The frame's centre → (0.5, 0.5); a corner → (0,0) / (1,1).
        XCTAssertEqual(map.normalizedPoint(fromView: CGPoint(x: 50, y: 50)), CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(map.normalizedPoint(fromView: CGPoint(x: 0, y: 25)), CGPoint(x: 0, y: 0))
        XCTAssertEqual(map.normalizedPoint(fromView: CGPoint(x: 100, y: 75)), CGPoint(x: 1, y: 1))
    }

    func test_normalizedPoint_nilOnTheLetterbox() {
        let map = PersonBrushCoordinateMap(imageFrameInView: CGRect(x: 0, y: 25, width: 100, height: 50))
        // y=10 is above the fitted photo (in the top letterbox bar) → paints nothing.
        XCTAssertNil(map.normalizedPoint(fromView: CGPoint(x: 50, y: 10)))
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
