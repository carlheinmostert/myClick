import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

final class ObscurerShapeTests: XCTestCase {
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

    // MARK: - EllipseObscurer

    func test_ellipse_blursBoxCentre_acrossSeam() {
        let img = stripes(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = EllipseObscurer().obscure(img, blurring: [box])!
        // The box interior is visibly rewritten by the app-default style fill.
        XCTAssertGreaterThan(changedFraction(out, img, in: box), 0.3)
    }

    func test_ellipse_coversBoxInterior() {
        let img = stripes(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = EllipseObscurer().obscure(img, blurring: [box])!
        // The upper half of the box (off-centre) still sits within the (expanded) ellipse and is
        // rewritten too — the coverage is the whole box, not just its centre.
        let upperHalf = CGRect(x: 30, y: 30, width: 40, height: 20)
        XCTAssertGreaterThan(changedFraction(out, img, in: upperHalf), 0.3)
    }

    func test_ellipse_noBoxes_returnsSameSizeImage() {
        let img = halves(40)
        let out = EllipseObscurer().obscure(img, blurring: [])!
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 40)
        // Empty boxes leave content untouched.
        XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5))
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
        let img = stripes(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let obscurer = SegmentationObscurer(segmenter: AllWhiteSegmenter())
        let out = obscurer.obscure(img, blurring: [box])!
        // The box interior (within the head region and silhouette) is visibly rewritten.
        XCTAssertGreaterThan(changedFraction(out, img, in: box), 0.3)
    }

    func test_segmentation_nilSegmenter_fallsBackAndBlursBox() {
        let img = stripes(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let obscurer = SegmentationObscurer(segmenter: NilSegmenter())
        let out = obscurer.obscure(img, blurring: [box])!
        // The fallback (ellipse) still rewrites the box interior — never a visible stranger.
        XCTAssertGreaterThan(changedFraction(out, img, in: box), 0.3)
    }

    func test_segmentation_noBoxes_returnsSameSizeImage() {
        let img = halves(40)
        let obscurer = SegmentationObscurer(segmenter: AllWhiteSegmenter())
        let out = obscurer.obscure(img, blurring: [])!
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 40)
        XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5))
    }
}
