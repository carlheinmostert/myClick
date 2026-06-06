import XCTest
import CoreGraphics
@testable import MyClick

/// Render-level coverage for `EllipseObscurer` (the higher-quality live-path obscurer).
///
/// These tests pin the observable pixel-level guarantee that matters for the privacy posture: a
/// regression that produces an invisible or misaligned blur — i.e. strangers left visible — must
/// fail here. The seam image and `pixel(_:_:_:)` helper mirror the style of `FaceObscurerTests`.
final class EllipseObscurerTests: XCTestCase {
    /// A flat, single-colour image. Any change at a sampled pixel can only come from the obscurer's
    /// blur (a uniform field stays uniform under Gaussian blur except where the masked original is
    /// blended in — but here we instead use a two-tone seam so the blur visibly mixes colours).
    private func solid(_ side: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// Left half red, right half green; the vertical seam sits at x = side/2. A blur straddling the
    /// seam mixes the two colours, which is detectable per-channel.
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

    /// Obscuring a centred face box must change the pixel at the box centre — the blur is applied
    /// and visible. A seam image is used so the change is a colour mix, not just a numerical nudge.
    func test_obscure_changesFaceBoxCentre() {
        let img = halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)   // centre at (50,50), straddles seam
        let out = EllipseObscurer().obscure(img, blurring: [box])!
        let before = pixel(img, 50, 50)
        let after = pixel(out, 50, 50)
        XCTAssertNotEqual(after, before, "face-box centre must change once the ellipse blur is applied")
        XCTAssertGreaterThan(after[0], 20, "some red bled across the seam")
        XCTAssertGreaterThan(after[1], 20, "some green bled across the seam")
    }

    /// A pixel well outside the face box must be left untouched: the obscurer blurs only the face,
    /// never the whole frame. (Background corners stay sharp — that is the design intent.)
    func test_obscure_leavesFarOutsidePixelUnchanged() {
        let img = halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let out = EllipseObscurer().obscure(img, blurring: [box])!
        // Top-left corner (5,5) is far from the box and its feathered ellipse: must be byte-identical.
        XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5),
                       "a pixel far outside the box must be untouched")
    }

    /// On a flat solid image a far-outside pixel is also unchanged — guards against accidentally
    /// blurring the entire frame regardless of content.
    func test_obscure_solidImage_farOutsidePixelUnchanged() {
        let img = solid(100, r: 0.2, g: 0.4, b: 0.6)
        let box = CGRect(x: 40, y: 40, width: 20, height: 20)
        let out = EllipseObscurer().obscure(img, blurring: [box])!
        XCTAssertEqual(pixel(out, 3, 3), pixel(img, 3, 3),
                       "far-corner pixel on a solid image must be untouched")
    }

    /// An empty boxes array is a no-op: the same image (same size, untouched content) is returned.
    func test_obscure_emptyBoxes_returnsImageUnchanged() {
        let img = halves(40)
        let out = EllipseObscurer().obscure(img, blurring: [])!
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 40)
        XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5))
        XCTAssertEqual(pixel(out, 30, 30), pixel(img, 30, 30))
    }
}
