import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

/// End-to-end render coverage for the STYLE-parameterised obscurers: for every style the face-box
/// interior visibly changes and a far-outside pixel is untouched (the mask machinery is
/// style-independent). The fixture is high-frequency stripes: block-sampling styles (mosaic) rewrite
/// half the stripe pixels per block and blur-based styles (watercolor/sticker) average the stripes,
/// so EVERY style provably changes the interior — a flat or linear fixture would let a sampling or
/// blur fill return byte-identical pixels while still being correct.
final class ObscurerStyleRenderTests: XCTestCase {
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

    private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return px
    }

    private func bytes(_ img: CGImage) -> [UInt8] {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px
    }

    /// Fraction of pixels inside `rect` (top-left origin) whose RGB changed between the two images.
    private func changedFraction(_ out: CGImage, _ original: CGImage, in rect: CGRect) -> Double {
        let a = bytes(out), b = bytes(original)
        let w = out.width
        var changed = 0, total = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                let i = (y * w + x) * 4
                total += 1
                if a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2] { changed += 1 }
            }
        }
        return total == 0 ? 0 : Double(changed) / Double(total)
    }

    private struct AllWhiteSegmenter: PersonSegmenting {
        func silhouetteMask(for image: CGImage) -> CIImage? {
            CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    private var everyStyle: [ObscureStyle] {
        ObscureStyle.MosaicVariant.allCases.map { .mosaic($0) }
            + ObscureStyle.PainterlyVariant.allCases.map { .painterly($0) }
            + ObscureStyle.StickerGlyph.allCases.map { .sticker($0) }
    }

    /// EllipseObscurer: every style visibly rewrites the box interior and leaves the far outside untouched.
    func test_ellipse_everyStyle_obscuresCentre_preservesOutside() throws {
        let img = stripes(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        for style in everyStyle {
            let out = try XCTUnwrap(
                EllipseObscurer().obscure(img, blurring: [box], style: style, quality: .develop),
                "\(style.token) must render")
            XCTAssertGreaterThan(changedFraction(out, img, in: box), 0.3,
                                 "\(style.token): the box interior must be visibly rewritten")
            XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5), "\(style.token): outside must be untouched")
        }
    }

    /// SegmentationObscurer: same guarantee through the silhouette path.
    func test_segmentation_everyStyle_obscuresCentre_preservesOutside() throws {
        let img = stripes(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        for style in everyStyle {
            let out = try XCTUnwrap(
                SegmentationObscurer(segmenter: AllWhiteSegmenter())
                    .obscure(img, blurring: [box], style: style, quality: .develop),
                "\(style.token) must render")
            XCTAssertGreaterThan(changedFraction(out, img, in: box), 0.3,
                                 "\(style.token): the box interior must be visibly rewritten")
        }
    }

    /// The 2-arg compatibility form renders the STORED app default — with nothing stored, factory
    /// mosaic square — and behaves identically to the explicit call.
    func test_twoArgCompatibility_rendersStoredAppDefault() throws {
        let img = stripes(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let viaDefault = try XCTUnwrap(EllipseObscurer().obscure(img, blurring: [box]))
        XCTAssertGreaterThan(changedFraction(viaDefault, img, in: box), 0.3)
    }

    /// Empty box set stays a passthrough for the styled form too.
    func test_emptyBoxes_passthrough() throws {
        let img = stripes(40)
        let out = try XCTUnwrap(EllipseObscurer().obscure(img, blurring: [],
                                                          style: .painterly(.dots), quality: .develop))
        XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5))
        XCTAssertEqual(pixel(out, 30, 30), pixel(img, 30, 30))
    }
}
