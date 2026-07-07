import XCTest
import CoreImage
import CoreGraphics
@testable import MyClick

final class StickerDecorationTests: XCTestCase {
    /// A solid mid-grey canvas, so any composited glyph pixel is detectable.
    private func grey(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// A solid red square "glyph" (opaque), injected in place of the bundled asset.
    private func redGlyph(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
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

    /// The glyph lands over the head box: the box centre turns red, a far corner stays grey.
    func test_decorate_compositesGlyphOverBox() throws {
        let side = 200
        let canvas = CIImage(cgImage: grey(side))
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let box = CGRect(x: 60, y: 60, width: 80, height: 80)   // top-left origin, centre (100,100)
        let out = StyleFill.decorateSticker(over: canvas, boxes: [box], glyphImage: redGlyph(64),
                                            imageHeight: CGFloat(side), extent: extent)
        let img = try XCTUnwrap(sharedObscurerContext.createCGImage(out, from: extent))
        let centre = pixel(img, 100, 100)
        XCTAssertGreaterThan(centre[0], 200, "box centre must be glyph-red")
        XCTAssertLessThan(centre[1], 80, "box centre must be glyph-red, not grey")
        let corner = pixel(img, 5, 5)
        XCTAssertEqual(corner[0], corner[1], accuracy: 3)   // still grey (r == g)
    }

    /// A nil glyph returns the input UNCHANGED — the guarantee never rests on artwork.
    func test_decorate_nilGlyph_returnsInputUnchanged() throws {
        let side = 100
        let canvas = CIImage(cgImage: grey(side))
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let out = StyleFill.decorateSticker(over: canvas, boxes: [CGRect(x: 20, y: 20, width: 40, height: 40)],
                                            glyphImage: nil, imageHeight: CGFloat(side), extent: extent)
        let img = try XCTUnwrap(sharedObscurerContext.createCGImage(out, from: extent))
        XCTAssertEqual(pixel(img, 40, 40), pixel(grey(side), 40, 40))
    }
}
