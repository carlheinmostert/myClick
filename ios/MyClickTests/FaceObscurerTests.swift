import XCTest
import CoreGraphics
@testable import MyClick

final class FaceObscurerTests: XCTestCase {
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

    func test_blursInsideBox_leavesFarOutsideUnchanged() {
        let img = halves(100)
        // Box straddling the red/green seam (seam at x=50); after blur the centre mixes colours.
        let out = FaceObscurer().obscure(img, blurring: [CGRect(x: 30, y: 30, width: 40, height: 40)])!
        let inside = pixel(out, 50, 50)        // near the seam, inside the box
        XCTAssertGreaterThan(inside[0], 20)     // some red bled in
        XCTAssertGreaterThan(inside[1], 20)     // some green bled in
        let outside = pixel(out, 5, 5)          // far corner, outside the box
        XCTAssertEqual(outside, pixel(img, 5, 5)) // byte-identical to the original
    }

    func test_noBoxes_returnsEquivalentImage() {
        let img = halves(40)
        let out = FaceObscurer().obscure(img, blurring: [])!
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 40)
    }
}
