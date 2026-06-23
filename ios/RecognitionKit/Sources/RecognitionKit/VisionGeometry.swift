import CoreGraphics

/// Shared coordinate-system glue for Vision detections (Refs #349).
///
/// Every Vision request reports a `boundingBox` normalised to `[0,1]` with a BOTTOM-LEFT origin.
/// Our pixel coordinates (`FaceBox.rect`, `ReviewFace`, the body boxes) use a TOP-LEFT origin, so
/// the y axis has to be flipped: the box's top edge in pixel space is `(1 - maxY) * height`
/// (Vision's `maxY` is the box's TOP edge measured from the bottom).
///
/// This is the single source of truth for that flip. `FaceDetector` and `HumanBodyDetector` both
/// route through `pixelRect(fromNormalized:imageWidth:imageHeight:)` so the transform can never
/// drift between detectors. It returns the raw flipped rect; callers apply their own
/// `.integral` / `.intersection(bounds)` as before.
public enum VisionGeometry {

    /// Convert a Vision normalised bounding box (origin BOTTOM-LEFT, `[0,1]`) to a pixel rect with
    /// a TOP-LEFT origin. The top-left y is `(1 - maxY) * height`; width/height scale by the image
    /// dimensions. No clamping or rounding — callers decide whether to `.integral` / intersect.
    public static func pixelRect(fromNormalized bb: CGRect,
                                 imageWidth w: CGFloat,
                                 imageHeight h: CGFloat) -> CGRect {
        CGRect(x: bb.minX * w,
               y: (1 - bb.maxY) * h,
               width: bb.width * w,
               height: bb.height * h)
    }
}
