import CoreGraphics

/// Horizontal mirror of a CGImage about its vertical centreline (issue #287).
///
/// The front camera's PREVIEW is mirrored on purpose (selfie feel), but everything we
/// CAPTURE/STORE/EMBED must be the true, un-mirrored image — a mirrored crop trains the matcher on a
/// flipped face and silently halves recall. The CameraSession capture path resolves an un-mirrored
/// orientation for the Mode-A still, but the enrolment commit path receives the already-oriented
/// (mirrored) front-camera frame, so it straightens that frame with this flip before re-detecting and
/// cropping.
///
/// Pure CoreGraphics (no CIContext) so the flip is deterministic and pixel-exact: flipping twice is the
/// identity, and a known corner pixel round-trips. Same dimensions in and out.
public extension CGImage {
    /// A new CGImage mirrored left<->right (x -> width-1-x), same width/height. nil only if a drawing
    /// context cannot be made (out-of-memory / unsupported format), which the caller treats fail-closed.
    func horizontallyFlipped() -> CGImage? {
        let w = width, h = height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrderDefault.rawValue
        guard let ctx = CGContext(data: nil,
                                  width: w, height: h,
                                  bitsPerComponent: 8,
                                  bytesPerRow: 0,
                                  space: colorSpace,
                                  bitmapInfo: bitmapInfo) else { return nil }
        ctx.interpolationQuality = .none   // a pure reflection: no resampling, so pixels round-trip exactly
        // Reflect about the vertical centreline: translate right by the width, then negate x.
        ctx.translateBy(x: CGFloat(w), y: 0)
        ctx.scaleBy(x: -1, y: 1)
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage()
    }
}
