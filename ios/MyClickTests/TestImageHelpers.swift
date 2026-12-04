import CoreGraphics

// Shared pixel-level CGImage factories for obscurer tests in MyClickTests.

/// Left half red, right half green; the vertical seam sits at x = side/2.
/// A blur straddling the seam mixes the two colours, detectable per-channel.
func halves(_ side: Int) -> CGImage {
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
func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    let cs = CGColorSpaceCreateDeviceRGB()
    var px = [UInt8](repeating: 0, count: 4)
    let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8,
                        bytesPerRow: 4, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
    return px
}
