import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

final class ObscurerShapeTests: XCTestCase {
    // MARK: - EllipseObscurer

    func test_ellipse_blursBoxCentre_acrossSeam() {
        let img = TestImageHelpers.halves(100)
        // Box straddling the red/green seam (seam at x=50); after blur the centre mixes colours.
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = EllipseObscurer().obscure(img, blurring: [box])!
        let inside = TestImageHelpers.pixel(out, 50, 50)   // box centre, on the seam, well inside the ellipse
        XCTAssertGreaterThan(inside[0], 20)     // some red bled in
        XCTAssertGreaterThan(inside[1], 20)     // some green bled in
    }

    func test_ellipse_coversBoxInterior() {
        let img = TestImageHelpers.halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = EllipseObscurer().obscure(img, blurring: [box])!
        // A point inside the box but off-centre still sits within the (expanded) ellipse and blurs.
        let inside = TestImageHelpers.pixel(out, 50, 40)   // centre column, upper-mid of the box, near the seam
        XCTAssertGreaterThan(inside[0], 20)
        XCTAssertGreaterThan(inside[1], 20)
    }

    func test_ellipse_noBoxes_returnsSameSizeImage() {
        let img = TestImageHelpers.halves(40)
        let out = EllipseObscurer().obscure(img, blurring: [])!
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 40)
        // Empty boxes leave content untouched.
        XCTAssertEqual(TestImageHelpers.pixel(out, 5, 5), TestImageHelpers.pixel(img, 5, 5))
    }

    // MARK: - SegmentationObscurer

    /// A fake segmenter that returns a solid-white mask the size of the input (whole image = person).
    private struct AllWhiteSegmenter: PersonSegmenting {
        func silhouetteMask(for image: CGImage) -> CIImage? {
            CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    /// A fake segmenter that always fails (forces fallback).
    private struct NilSegmenter: PersonSegmenting {
        func silhouetteMask(for image: CGImage) -> CIImage? { nil }
    }

    func test_segmentation_withWhiteSilhouette_blursHeadRegion() {
        let img = TestImageHelpers.halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let obscurer = SegmentationObscurer(segmenter: AllWhiteSegmenter())
        let out = obscurer.obscure(img, blurring: [box])!
        let inside = TestImageHelpers.pixel(out, 50, 50)   // box centre, within the head region and silhouette
        XCTAssertGreaterThan(inside[0], 20)
        XCTAssertGreaterThan(inside[1], 20)
    }

    func test_segmentation_nilSegmenter_fallsBackAndBlursBox() {
        let img = TestImageHelpers.halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let obscurer = SegmentationObscurer(segmenter: NilSegmenter())
        let out = obscurer.obscure(img, blurring: [box])!
        let inside = TestImageHelpers.pixel(out, 50, 50)   // fallback (ellipse) still blurs the box centre
        XCTAssertGreaterThan(inside[0], 20)
        XCTAssertGreaterThan(inside[1], 20)
    }

    func test_segmentation_noBoxes_returnsSameSizeImage() {
        let img = TestImageHelpers.halves(40)
        let obscurer = SegmentationObscurer(segmenter: AllWhiteSegmenter())
        let out = obscurer.obscure(img, blurring: [])!
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 40)
        XCTAssertEqual(TestImageHelpers.pixel(out, 5, 5), TestImageHelpers.pixel(img, 5, 5))
    }
}
