import CoreGraphics

/// Geometry for the capture path's rotation passes (spec section 4.3): detect on an in-plane
/// rotation of the FULL frame, then map each detected box back to the original image's coordinates.
///
/// Coordinate convention matches `FaceBox`/Vision output: pixel coordinates with a TOP-LEFT origin
/// (x right, y down). The rotation is in-plane, about each canvas's own centre, by `degrees`
/// counter-clockwise as seen on screen (positive = CCW in the on-screen, y-down frame).
///
/// A box detected in the rotated canvas is axis-aligned in that canvas; once rotated back it is no
/// longer perfectly axis-aligned, so we keep the detected width/height and relocate only the centre.
/// This yields a slightly generous box, which is the safe direction (fail-closed: extra coverage,
/// never less). The function is pure and unit-tested.
public enum RotatedBoxMapping {
    /// Map `box`, detected in a canvas of size `rotatedSize` that was produced by rotating an image
    /// of size `originalSize` by `degrees`, back into the original image's coordinate space.
    ///
    /// - Parameters:
    ///   - box: the detected rect in the rotated canvas (top-left origin).
    ///   - degrees: the rotation applied to produce the canvas, CCW-positive in the y-down frame.
    ///   - originalSize: pixel size of the original (un-rotated) image.
    ///   - rotatedSize: pixel size of the rotated canvas the box was detected in.
    /// - Returns: the box's rect in the original image's coordinate space.
    public static func unmap(_ box: CGRect,
                             degrees: Double,
                             originalSize: CGSize,
                             rotatedSize: CGSize) -> CGRect {
        // Centre of the detected box in the rotated canvas.
        let bc = CGPoint(x: box.midX, y: box.midY)
        // Translate so the rotated canvas's centre is the origin.
        let rc = CGPoint(x: rotatedSize.width / 2, y: rotatedSize.height / 2)
        let v = CGPoint(x: bc.x - rc.x, y: bc.y - rc.y)
        // Apply the INVERSE rotation (-degrees) to undo the canvas rotation.
        // Screen frame is y-down, so a CCW-on-screen rotation by t maps a point by the standard
        // y-down rotation matrix; the inverse uses -t.
        let t = -degrees * .pi / 180.0
        let cosT = cos(t), sinT = sin(t)
        let ux = Double(v.x) * cosT - Double(v.y) * sinT
        let uy = Double(v.x) * sinT + Double(v.y) * cosT
        // Translate into the original image's coordinate space (origin at its centre).
        let oc = CGPoint(x: originalSize.width / 2, y: originalSize.height / 2)
        let centre = CGPoint(x: CGFloat(ux) + oc.x, y: CGFloat(uy) + oc.y)
        // Keep the detected box's dimensions; relocate the centre.
        return CGRect(x: centre.x - box.width / 2,
                      y: centre.y - box.height / 2,
                      width: box.width,
                      height: box.height)
    }
}
