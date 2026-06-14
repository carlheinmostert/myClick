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
    /// Left half red, right half green; the vertical seam sits at x = side/2.
    private func halves(_ side: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side / 2, height: side))
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: side / 2, y: 0, width: side / 2, height: side))
        return ctx.makeImage()!
    }

    /// Reads the RGBA bytes of one pixel at top-left coordinates (x, y).
    private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let cs = CGColorSpaceCreateDeviceRGB()
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8,
                            bytesPerRow: 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return px
    }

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
        let img = halves(40)
        let out = SegmentationObscurer(segmenter: AllWhiteSegmenter()).obscure(img, blurring: [])!
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 40)
        XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5))
        XCTAssertEqual(pixel(out, 30, 30), pixel(img, 30, 30))
    }

    /// Happy path: with a usable silhouette, the face-box centre is blurred (colour mix across seam).
    func test_obscure_withSilhouette_changesFaceBoxCentre() {
        let img = halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)   // centre (50,50), straddles seam
        let out = SegmentationObscurer(segmenter: AllWhiteSegmenter()).obscure(img, blurring: [box])!
        XCTAssertNotEqual(pixel(out, 50, 50), pixel(img, 50, 50),
                          "face-box centre must change when segmentation provides a head mask")
        let after = pixel(out, 50, 50)
        XCTAssertGreaterThan(after[0], 20)
        XCTAssertGreaterThan(after[1], 20)
    }

    /// Documented fallback: when person-segmentation is unavailable/errors (segmenter returns nil),
    /// `SegmentationObscurer` delegates to the EllipseObscurer path. Assert the blur is STILL applied
    /// — the face-box centre still changes — so a stranger is never left visible on the fallback.
    func test_obscure_segmentationUnavailable_fallsBackAndStillBlurs() {
        let img = halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = SegmentationObscurer(segmenter: NilSegmenter()).obscure(img, blurring: [box])!
        XCTAssertNotEqual(pixel(out, 50, 50), pixel(img, 50, 50),
                          "fallback (ellipse) must still blur the face-box centre")
        let after = pixel(out, 50, 50)
        XCTAssertGreaterThan(after[0], 20, "some red bled across the seam on the fallback path")
        XCTAssertGreaterThan(after[1], 20, "some green bled across the seam on the fallback path")
    }

    /// On the fallback path a pixel far outside the box must remain untouched (no whole-frame blur).
    func test_obscure_fallback_leavesFarOutsidePixelUnchanged() {
        let img = halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = SegmentationObscurer(segmenter: NilSegmenter()).obscure(img, blurring: [box])!
        XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5),
                       "a far-outside pixel must be untouched on the fallback path")
    }
}
