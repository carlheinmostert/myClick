import XCTest
import CoreGraphics

/// Shared pixel-manipulation helpers for obscurer render tests.
///
/// `EllipseObscurerTests`, `FaceObscurerTests`, and `SegmentationObscurerTests` all need the same
/// two-tone seam image and single-pixel reader. Extracted here to remove the triplication and to
/// keep each test's assertion logic uncluttered by setup boilerplate.
enum ObscurerTestSupport {

    /// Left half red, right half green; the vertical seam sits at x = side/2. A Gaussian blur
    /// straddling the seam mixes the two colours, giving a detectable per-channel signal without
    /// requiring a real face image.
    static func halves(_ side: Int) -> CGImage {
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

    /// A flat, single-colour image. Useful for "far-outside-box stays byte-identical" assertions
    /// where a two-tone image would give a trivially-unchanged reading for the wrong reason.
    static func solid(_ side: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// Reads the RGBA bytes of one pixel at top-left coordinates (x, y). Drawing the full source
    /// image into a 1×1 context at the correct negative offset is the standard technique for
    /// single-pixel sampling without touching the raw buffer pointer.
    static func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let cs = CGColorSpaceCreateDeviceRGB()
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8,
                            bytesPerRow: 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y),
                                 width: img.width, height: img.height))
        return px
    }
}
