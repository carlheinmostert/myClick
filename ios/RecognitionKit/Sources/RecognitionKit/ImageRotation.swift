import CoreImage
import CoreGraphics

/// Rotates a CGImage in-plane about its centre for the capture path's rotation passes
/// (spec section 4.3). The output canvas is enlarged to hold the whole rotated image (no clipping),
/// so a tilted face near an edge is not lost. Pairs with `RotatedBoxMapping.unmap`, which uses the
/// SAME angle convention: `degrees` is counter-clockwise as seen on screen (a y-down frame).
public enum ImageRotation {
    /// Rotate `image` by `degrees` (CCW on-screen) about its centre.
    /// - Returns: the rotated CGImage and its pixel size, or nil if rendering failed.
    ///   The size is what `RotatedBoxMapping.unmap` expects for `rotatedSize`.
    public static func rotate(_ image: CGImage,
                              degrees: Double,
                              context: CIContext = CIContext()) -> (image: CGImage, size: CGSize)? {
        guard degrees != 0 else { return (image, CGSize(width: image.width, height: image.height)) }
        let ci = CIImage(cgImage: image)
        // CoreImage uses a y-UP frame, so an on-screen CCW rotation (y-down) is a CW rotation here:
        // negate the angle to keep the convention aligned with RotatedBoxMapping.unmap.
        let radians = -degrees * .pi / 180.0
        let rotated = ci.transformed(by: CGAffineTransform(rotationAngle: radians))
        // transformed() keeps the origin; re-anchor the enlarged extent to (0,0) for a clean canvas.
        let extent = rotated.extent
        let anchored = rotated.transformed(by: CGAffineTransform(translationX: -extent.minX,
                                                                 y: -extent.minY))
        let outRect = CGRect(origin: .zero, size: extent.size)
        guard let cg = context.createCGImage(anchored, from: outRect) else { return nil }
        return (cg, CGSize(width: cg.width, height: cg.height))
    }
}
