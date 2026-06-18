// MyClickTests/TestImageHelpers.swift
import CoreGraphics

/// Shared image-building helpers used across obscurer and processor tests.
enum TestImageHelpers {
    /// Left half red, right half green; the vertical seam sits at x = side/2.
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

    /// Solid single-colour image filled with `color` (defaults to opaque blue).
    static func solid(width: Int = 4, height: Int = 4,
                      color: CGColor = CGColor(red: 0, green: 0, blue: 1, alpha: 1)) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    /// Reads the RGBA bytes of one pixel at top-left coordinates (x, y).
    static func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let cs = CGColorSpaceCreateDeviceRGB()
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8,
                            bytesPerRow: 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return px
    }
}
