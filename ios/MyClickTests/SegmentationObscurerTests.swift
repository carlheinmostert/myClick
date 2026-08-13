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

    /// High-frequency stripes (4 px), so ANY obscuring fill visibly rewrites the box interior:
    /// block-sampling styles (the mosaic app default) rewrite half the stripe pixels per block, and
    /// blur-based fills average the stripes (Obscure Styles v2 retired the Gaussian fill).
    private func stripes(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in stride(from: 0, to: side, by: 4) {
            let red = (x / 4) % 2 == 0
            ctx.setFillColor(CGColor(red: red ? 1 : 0, green: red ? 0 : 1, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 4, height: side))
        }
        return ctx.makeImage()!
    }

    /// Fraction of pixels inside `rect` (top-left origin) whose RGB changed between the two images.
    private func changedFraction(_ out: CGImage, _ original: CGImage, in rect: CGRect) -> Double {
        func bytes(_ img: CGImage) -> [UInt8] {
            let w = img.width, h = img.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return px
        }
        let a = bytes(out), b = bytes(original)
        var changed = 0, total = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                let i = (y * out.width + x) * 4
                total += 1
                if a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2] { changed += 1 }
            }
        }
        return total == 0 ? 0 : Double(changed) / Double(total)
    }

    /// Happy path: with a usable silhouette, the face-box interior is visibly rewritten by the
    /// app-default style fill (Obscure Styles v2: factory mosaic square, not the retired Gaussian).
    func test_obscure_withSilhouette_changesFaceBoxCentre() {
        let img = stripes(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)   // centre (50,50)
        let out = SegmentationObscurer(segmenter: AllWhiteSegmenter()).obscure(img, blurring: [box])!
        XCTAssertGreaterThan(changedFraction(out, img, in: box), 0.3,
                             "the box interior must change when segmentation provides a head mask")
    }

    /// Documented fallback: when person-segmentation is unavailable/errors (segmenter returns nil),
    /// `SegmentationObscurer` delegates to the EllipseObscurer path. Assert the fill is STILL applied
    /// — the box interior is still rewritten — so a stranger is never left visible on the fallback.
    func test_obscure_segmentationUnavailable_fallsBackAndStillBlurs() {
        let img = stripes(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = SegmentationObscurer(segmenter: NilSegmenter()).obscure(img, blurring: [box])!
        XCTAssertGreaterThan(changedFraction(out, img, in: box), 0.3,
                             "fallback (ellipse) must still rewrite the face-box interior")
    }

    /// On the fallback path a pixel far outside the box must remain untouched (no whole-frame blur).
    func test_obscure_fallback_leavesFarOutsidePixelUnchanged() {
        let img = halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = SegmentationObscurer(segmenter: NilSegmenter()).obscure(img, blurring: [box])!
        XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5),
                       "a far-outside pixel must be untouched on the fallback path")
    }

    // MARK: - A70 stage timings (instrumentation only)

    /// A segmenter that takes a KNOWN, non-trivial amount of time. Asserting `> 0` on a timer proves almost
    /// nothing — two consecutive clock reads are already `> 0` — so the sleep is what makes the assertion
    /// mean "this timer wraps the segmenter call" rather than "some time passed somewhere".
    private struct SlowSegmenter: PersonSegmenting {
        static let delay: TimeInterval = 0.05
        func silhouetteMask(for image: CGImage) -> CIImage? {
            Thread.sleep(forTimeInterval: Self.delay)
            return CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    /// **THE ASSERTION THAT MATTERS FOR A70.** The split was added to the live obscure path on the condition
    /// that it change nothing about what gets hidden. So: the same image, the same boxes, the same segmenter,
    /// obscured once WITH a timing sink and once WITHOUT, must come back byte-identical.
    ///
    /// Any behaviour change breaks this — a reordered guard, a fallback taken on a different branch, a
    /// different fill. That is the point.
    func test_a70_obscureSplit_changesNoPixel() {
        let img = stripes(100)
        let boxes = [CGRect(x: 30, y: 30, width: 40, height: 40)]
        let withSink = SegmentationObscurer(segmenter: AllWhiteSegmenter(),
                                            stageTimings: ObscureStageTimings())
            .obscure(img, blurring: boxes)!
        let without = SegmentationObscurer(segmenter: AllWhiteSegmenter()).obscure(img, blurring: boxes)!

        XCTAssertEqual(withSink.width, without.width)
        XCTAssertEqual(withSink.height, without.height)
        for (x, y) in [(5, 5), (50, 50), (31, 31), (69, 69), (95, 95)] {
            XCTAssertEqual(pixel(withSink, x, y), pixel(without, x, y),
                           "pixel (\(x),\(y)) differs with the A70 sink attached — the instrumentation "
                           + "changed the render, which it was not allowed to do")
        }
    }

    /// EVERY STAGE IS POPULATED, and the segmentation one is pinned to a known duration so the test cannot
    /// pass on a timer that wraps the wrong call. `maskGraph` is asserted only as non-negative and BELOW
    /// `rasterise`: CoreImage is lazy, so graph construction is near-free and the rasterise carries what the
    /// graph looks like it should cost — that ordering IS the finding this split exists to record.
    func test_a70_stageTimings_arePopulated_andSegmentationIsTheSegmenterCall() {
        let sink = ObscureStageTimings()
        let img = stripes(100)
        let boxes = [CGRect(x: 30, y: 30, width: 40, height: 40)]
        _ = SegmentationObscurer(segmenter: SlowSegmenter(), stageTimings: sink)
            .obscure(img, blurring: boxes)

        XCTAssertGreaterThanOrEqual(sink.segmentation, SlowSegmenter.delay,
                                    "the segmentation timer must span the segmenter call itself; got "
                                    + "\(sink.segmentation)s against a \(SlowSegmenter.delay)s sleep")
        XCTAssertLessThan(sink.segmentation, SlowSegmenter.delay * 10,
                          "the segmentation timer is spanning far more than the segmenter call")
        XCTAssertGreaterThan(sink.rasterise, 0, "the rasterise stage never ran")
        XCTAssertGreaterThanOrEqual(sink.maskGraph, 0)
        XCTAssertLessThan(sink.maskGraph, sink.rasterise,
                          "graph construction (\(sink.maskGraph)s) is not cheaper than the rasterise "
                          + "(\(sink.rasterise)s) — CoreImage stopped being lazy, and the comments on "
                          + "`ObscureStageTimings` are now wrong")
    }

    /// The sink must be RESETTABLE, and reset to zero — the video worker owns one obscurer across every clip
    /// it renders, so without this a render would report the sum of every clip since launch.
    func test_a70_stageTimings_reset_zeroesEveryStage() {
        let sink = ObscureStageTimings()
        _ = SegmentationObscurer(segmenter: AllWhiteSegmenter(), stageTimings: sink)
            .obscure(stripes(100), blurring: [CGRect(x: 30, y: 30, width: 40, height: 40)])
        XCTAssertGreaterThan(sink.segmentation + sink.maskGraph + sink.rasterise, 0,
                             "nothing was accumulated, so the reset below would prove nothing")
        sink.reset()
        XCTAssertEqual(sink.segmentation, 0)
        XCTAssertEqual(sink.maskGraph, 0)
        XCTAssertEqual(sink.rasterise, 0)
    }

    /// The default sink is NIL for everything except the video render worker's own obscurer, and it reaches
    /// the caller through the PROTOCOL (an existential) rather than a concrete type — which is the only
    /// reason `VideoRenderWorker` can read it at all.
    func test_a70_stageTimings_defaultIsNil_andIsVisibleThroughTheProtocol() {
        let plain: ImageObscuring = SegmentationObscurer(segmenter: AllWhiteSegmenter())
        XCTAssertNil(plain.stageTimings, "no sink unless one is asked for")
        let ellipse: ImageObscuring = EllipseObscurer()
        XCTAssertNil(ellipse.stageTimings, "an obscurer that keeps no timings inherits the nil default")

        let sink = ObscureStageTimings()
        let measured: ImageObscuring = SegmentationObscurer(segmenter: AllWhiteSegmenter(), stageTimings: sink)
        XCTAssertTrue(measured.stageTimings === sink,
                      "the sink must be reachable through the EXISTENTIAL — a property that dispatched "
                      + "statically to the extension default would read nil forever and the render's "
                      + "obscure split would silently measure nothing")
    }
}
