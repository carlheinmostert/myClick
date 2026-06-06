import CoreImage
import CoreGraphics

/// Shared infrastructure for the three obscurers (`FaceObscurer`, `EllipseObscurer`,
/// `SegmentationObscurer`). Kept in one place so the resource and the duplicated math live together.

/// One `CIContext` reused by every obscurer. Apple recommends creating a `CIContext` once and
/// reusing it — three separate instances (one per obscurer) miss GPU-resource sharing for no benefit.
/// `.workingColorSpace: NSNull()` preserves colours: no working-colour-space conversion of pixels.
let sharedObscurerContext = CIContext(options: [.workingColorSpace: NSNull()])

/// Blur radius + feather radius derived from a set of face boxes, computed in a single O(n) pass.
///
/// The radius scales with the *largest* face so big heads blur enough; the floors keep small faces
/// safe. Both `EllipseObscurer` and `SegmentationObscurer` need exactly this pair from exactly the
/// same `maxBoxWidth`, so the scan is shared rather than duplicated.
///
/// `boxes` is expected to be non-empty (every obscurer early-returns on an empty set before calling
/// this); `??` falls back to the configured floors only as a defensive no-crash guarantee.
func obscureRadii(for boxes: [CGRect], config: RecognitionConfig) -> (blur: Double, feather: Double) {
    let maxBoxWidth = boxes.map { Double($0.width) }.max() ?? config.minBlurRadius
    let blur = max(config.minBlurRadius, maxBoxWidth * config.blurScale)
    let feather = max(config.minEllipseFeather, maxBoxWidth * config.ellipseFeatherScale)
    return (blur, feather)
}
