import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

/// Render-level coverage for `SegmentationObscurer` (the saved/review-path obscurer).
///
/// Vision's `VNGeneratePersonSegmentationRequest` cannot be exercised deterministically here — on a
/// synthetic two-tone test image it will not reliably detect a "person", and its real availability
/// varies by simulator/runtime. So segmentation is driven through the injectable `PersonSegmenting`
/// seam: an all-white fake (whole image = person) for the happy path, and a nil fake to force the
/// documented fallback. Both assert the same privacy guarantee — the face-box centre is blurred.
final class SegmentationObscurerTests: XCTestCase {

    /// Whole image is "person": exercises the segmentation head-mask path (not the fallback).
    private struct AllWhiteSegmenter: PersonSegmenting {
        func silhouetteMask(for image: CGImage) -> CIImage? {
            CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    /// Always fails: forces the documented fallback to the EllipseObscurer path.
    private struct NilSegmenter: PersonSegmenting {
        func silhouetteMask(for image: CGImage) -> CIImage? { nil }
    }

    /// An empty boxes array is a no-op regardless of the segmenter: same-size, untouched image back.
    func test_obscure_emptyBoxes_returnsImageUnchanged() {
        let img = ObscurerTestSupport.halves(40)
        let out = SegmentationObscurer(segmenter: AllWhiteSegmenter()).obscure(img, blurring: [])!
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 40)
        XCTAssertEqual(ObscurerTestSupport.pixel(out, 5, 5), ObscurerTestSupport.pixel(img, 5, 5))
        XCTAssertEqual(ObscurerTestSupport.pixel(out, 30, 30), ObscurerTestSupport.pixel(img, 30, 30))
    }

    /// Happy path: with a usable silhouette, the face-box centre is blurred (colour mix across seam).
    func test_obscure_withSilhouette_changesFaceBoxCentre() {
        let img = ObscurerTestSupport.halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)   // centre (50,50), straddles seam
        let out = SegmentationObscurer(segmenter: AllWhiteSegmenter()).obscure(img, blurring: [box])!
        XCTAssertNotEqual(ObscurerTestSupport.pixel(out, 50, 50), ObscurerTestSupport.pixel(img, 50, 50),
                          "face-box centre must change when segmentation provides a head mask")
        let after = ObscurerTestSupport.pixel(out, 50, 50)
        XCTAssertGreaterThan(after[0], 20)
        XCTAssertGreaterThan(after[1], 20)
    }

    /// Documented fallback: when person-segmentation is unavailable/errors (segmenter returns nil),
    /// `SegmentationObscurer` delegates to the EllipseObscurer path. Assert the blur is STILL applied
    /// — the face-box centre still changes — so a stranger is never left visible on the fallback.
    func test_obscure_segmentationUnavailable_fallsBackAndStillBlurs() {
        let img = ObscurerTestSupport.halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = SegmentationObscurer(segmenter: NilSegmenter()).obscure(img, blurring: [box])!
        XCTAssertNotEqual(ObscurerTestSupport.pixel(out, 50, 50), ObscurerTestSupport.pixel(img, 50, 50),
                          "fallback (ellipse) must still blur the face-box centre")
        let after = ObscurerTestSupport.pixel(out, 50, 50)
        XCTAssertGreaterThan(after[0], 20, "some red bled across the seam on the fallback path")
        XCTAssertGreaterThan(after[1], 20, "some green bled across the seam on the fallback path")
    }

    /// On the fallback path a pixel far outside the box must remain untouched (no whole-frame blur).
    func test_obscure_fallback_leavesFarOutsidePixelUnchanged() {
        let img = ObscurerTestSupport.halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = SegmentationObscurer(segmenter: NilSegmenter()).obscure(img, blurring: [box])!
        XCTAssertEqual(ObscurerTestSupport.pixel(out, 5, 5), ObscurerTestSupport.pixel(img, 5, 5),
                       "a far-outside pixel must be untouched on the fallback path")
    }
}
