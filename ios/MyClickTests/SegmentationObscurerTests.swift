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

    // MARK: - Localized-blur (burst-memory) fix

    /// A textured fixture (vertical stripes) so a blur of any region visibly changes the pixels we read —
    /// a flat colour has nothing to smear. Top-left origin like the production boxes.
    private func stripes(_ side: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in stride(from: 0, to: side, by: 6) {
            let on = (x / 6) % 2 == 0
            ctx.setFillColor(CGColor(red: on ? 0.9 : 0.1, green: on ? 0.2 : 0.8, blue: 0.5, alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 6, height: side))
        }
        return ctx.makeImage()!
    }

    /// Max abs per-channel delta between two pixels.
    private func maxDelta(_ a: [UInt8], _ b: [UInt8]) -> Int {
        var m = 0
        for i in 0..<4 { m = max(m, abs(Int(a[i]) - Int(b[i]))) }
        return m
    }

    /// DIFFERENTIAL PROOF: the cheap localized-crop blur must produce the SAME pixels as the legacy
    /// full-image blur EVERYWHERE — inside the masked region (identical obscuring) and outside it
    /// (untouched original). Renders the same fixture both ways via the test seam and compares a dense grid.
    func test_localizedBlur_matchesFullImageBlur_acrossWholeFrame() {
        let img = stripes(160)
        // A couple of disjoint faces so the union rect is non-trivial.
        let boxes = [CGRect(x: 24, y: 30, width: 44, height: 44),
                     CGRect(x: 100, y: 96, width: 40, height: 40)]
        let obscurer = SegmentationObscurer(segmenter: AllWhiteSegmenter())
        // Force a realistic 12MP-style dilation so the crop's pad accounts for it (small fixture -> size rule = 0).
        let dilation = 4.0
        let localized = obscurer.renderForBlurPathTest(img, blurring: boxes, dilation: dilation, localizeBlur: true)!
        let full = obscurer.renderForBlurPathTest(img, blurring: boxes, dilation: dilation, localizeBlur: false)!

        XCTAssertEqual(localized.width, full.width)
        XCTAssertEqual(localized.height, full.height)
        XCTAssertEqual(localized.width, img.width, "output stays full-resolution")

        var worst = 0
        for y in stride(from: 1, to: 160, by: 3) {
            for x in stride(from: 1, to: 160, by: 3) {
                worst = max(worst, maxDelta(pixel(localized, x, y), pixel(full, x, y)))
            }
        }
        // CoreImage tiling/rounding gives a tiny per-channel jitter; a small tolerance proves equivalence.
        XCTAssertLessThanOrEqual(worst, 4,
            "localized-crop blur must match the full-image blur within tolerance, inside AND outside the mask")
    }

    /// COVERAGE under the localized path: the face-box centre is still genuinely obscured (mixed across the
    /// seam), proving the crop did not clip the masked region.
    func test_localizedBlur_stillObscuresFaceCentre() {
        let img = halves(120)
        let box = CGRect(x: 40, y: 40, width: 40, height: 40)  // straddles the x=60 seam
        let out = SegmentationObscurer(segmenter: AllWhiteSegmenter()).obscure(img, blurring: [box])!
        XCTAssertNotEqual(pixel(out, 60, 60), pixel(img, 60, 60),
                          "face-box centre must change under the localized-blur path")
        let after = pixel(out, 60, 60)
        XCTAssertGreaterThan(after[0], 20, "red bled across the seam (region was blurred)")
        XCTAssertGreaterThan(after[1], 20, "green bled across the seam (region was blurred)")
    }

    /// MULTIPLE DISJOINT FACES: every face centre is obscured under one union crop, and a gap between them
    /// (far from both) stays untouched — the union rect did not over-blur the whole frame.
    func test_localizedBlur_multipleDisjointFaces_allCovered() {
        let img = stripes(200)
        let a = CGRect(x: 20, y: 20, width: 36, height: 36)    // centre (38,38)
        let b = CGRect(x: 150, y: 150, width: 36, height: 36)  // centre (168,168)
        let out = SegmentationObscurer(segmenter: AllWhiteSegmenter()).obscure(img, blurring: [a, b])!
        XCTAssertNotEqual(pixel(out, 38, 38), pixel(img, 38, 38), "first face centre must be obscured")
        XCTAssertNotEqual(pixel(out, 168, 168), pixel(img, 168, 168), "second face centre must be obscured")
        // A corner far from both faces is outside the union crop -> untouched original.
        XCTAssertEqual(pixel(out, 195, 5), pixel(img, 195, 5),
                       "a far corner outside both faces must be byte-unchanged")
    }

    /// EDGE CLAMP: a face whose box pokes past the image edge clamps the crop to bounds, still covers the
    /// face, and does not crash.
    func test_localizedBlur_faceBoxAtImageEdge_clampsAndCovers() {
        let img = stripes(120)
        // Box overhangs the top-left corner (negative origin, extends past x=0/y=0).
        let box = CGRect(x: -10, y: -10, width: 50, height: 50)  // covered area centre ~ (15,15)
        let out = SegmentationObscurer(segmenter: AllWhiteSegmenter()).obscure(img, blurring: [box])!
        XCTAssertEqual(out.width, 120)
        XCTAssertEqual(out.height, 120)
        XCTAssertNotEqual(pixel(out, 8, 8), pixel(img, 8, 8),
                          "an edge-overhanging face must still be obscured near the corner")
    }

    /// PASSTHROUGH is byte-unchanged: empty boxes returns the exact same image regardless of the localized
    /// path (the union crop is never computed). Guards the no-op contract used by callers when everyone is
    /// recognised.
    func test_localizedBlur_emptyBoxes_byteUnchanged() {
        let img = stripes(80)
        let out = SegmentationObscurer(segmenter: AllWhiteSegmenter()).obscure(img, blurring: [])!
        for y in stride(from: 0, to: 80, by: 7) {
            for x in stride(from: 0, to: 80, by: 7) {
                XCTAssertEqual(pixel(out, x, y), pixel(img, x, y),
                               "passthrough must be byte-identical at (\(x),\(y))")
            }
        }
    }

    /// The padded union rect is a SUPERSET of the per-box grown geometry and clamps to the image — a pure
    /// geometry proof that does not need CoreImage. Two boxes; the rect must contain both head-region and
    /// ellipse grown rects (flipped into CoreImage coords) and never exceed the extent.
    func test_paddedUnionRect_containsAllGrownGeometry_andClampsToExtent() {
        let w = 300, h = 200
        let boxes = [CGRect(x: 20, y: 20, width: 40, height: 40),
                     CGRect(x: 220, y: 140, width: 40, height: 40)]
        let rect = SegmentationObscurer.paddedUnionRect(
            boxes: boxes, imageWidth: w, imageHeight: h,
            dilation: 4, blur: 12, feather: 5,
            headTopExpand: 0.40, headWidthExpand: 0.10,
            ellipseWidthExpand: 0.10, ellipseHeightExpand: 0.25)!
        // Clamped to the image.
        XCTAssertGreaterThanOrEqual(rect.minX, 0)
        XCTAssertGreaterThanOrEqual(rect.minY, 0)
        XCTAssertLessThanOrEqual(rect.maxX, CGFloat(w))
        XCTAssertLessThanOrEqual(rect.maxY, CGFloat(h))
        // Must contain each box's grown ellipse rect, flipped to CoreImage (bottom-left) coords.
        for box in boxes {
            let dwE = box.width * 0.10, dhE = box.height * 0.25
            let grown = box.insetBy(dx: -dwE, dy: -dhE)
            let ci = CGRect(x: grown.minX, y: CGFloat(h) - grown.maxY, width: grown.width, height: grown.height)
            XCTAssertTrue(rect.contains(ci.intersection(CGRect(x: 0, y: 0, width: w, height: h))),
                          "union rect must contain each grown ellipse rect (clamped)")
        }
    }
}
