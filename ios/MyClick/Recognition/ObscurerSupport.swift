import CoreImage
import CoreGraphics

/// Shared infrastructure for the three obscurers (`FaceObscurer`, `EllipseObscurer`,
/// `SegmentationObscurer`). Kept in one place so the resource and the duplicated math live together.

/// One `CIContext` reused by every obscurer. Apple recommends creating a `CIContext` once and
/// reusing it — three separate instances (one per obscurer) miss GPU-resource sharing for no benefit.
/// `.workingColorSpace: NSNull()` preserves colours: no working-colour-space conversion of pixels.
/// `.cacheIntermediates: false` (burst CoreImage leak fix): each obscure is a one-shot full-res render that
/// reuses nothing, so CoreImage's default intermediate cache only accumulates across a burst (the device VM
/// breakdown named "CoreImage" as the ~2 GB stuck pile). Disabling it stops the accumulation at the source —
/// belt-and-braces with the per-capture `clearCaches()` in the pocket-writer.
let sharedObscurerContext = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

/// Blur radius + feather radius derived from a set of face boxes, computed in a single O(n) pass.
///
/// The radius scales with the *largest* face so big heads blur enough; the floors keep small faces
/// safe. Both `EllipseObscurer` and `SegmentationObscurer` need exactly this pair from exactly the
/// same `maxBoxWidth`, so the scan is shared rather than duplicated.
///
/// The feather is also *capped* (`maxFeatherScale`) relative to face width. Because the opaque core
/// is grown outward by the feather radius before blurring (see `featherOutward`), the feather can
/// never erode inward into the face — but an unbounded feather could still spread the soft ramp far
/// enough to veil unrelated content. The cap keeps the outward-only ramp bounded.
///
/// `boxes` is expected to be non-empty (every obscurer early-returns on an empty set before calling
/// this); `??` falls back to the configured floors only as a defensive no-crash guarantee.
func obscureRadii(for boxes: [CGRect], config: RecognitionConfig) -> (blur: Double, feather: Double) {
    let maxBoxWidth = boxes.map { Double($0.width) }.max() ?? config.minBlurRadius
    let blur = max(config.minBlurRadius, maxBoxWidth * config.blurScale)
    let rawFeather = max(config.minEllipseFeather, maxBoxWidth * config.ellipseFeatherScale)
    let feather = min(rawFeather, maxBoxWidth * config.maxFeatherScale)
    return (blur, feather)
}

/// Turn a hard white-on-black coverage mask into a soft-edged one whose feather ramp lives
/// *entirely outside* the covered region — the opaque core stays a hard 1.0.
///
/// This is the fail-closed fix for the translucent-edge leak: a plain Gaussian blur of the mask
/// spreads the white→black ramp *both* inward and outward, eroding the opaque core inward and
/// leaving a translucent ring over the face that high-contrast faces read straight through. Instead
/// we expand-then-feather *outward only* (honouring the Head-Cutout Obscuring design, section 5):
///
///   1. **Dilate** the mask outward by the feather radius (`CIMorphologyMaximum`), so the white
///      region grows to absorb the inward half of the subsequent blur.
///   2. **Gaussian-blur** to soften the (now outward-shifted) edge into a ramp.
///   3. **Re-threshold upward** so every pixel at or above `maskOpaqueThreshold` snaps back to a
///      hard 1.0. This pins the core fully opaque and confines the soft ramp to the grown margin —
///      the original (un-grown) head region can never drop below full coverage.
///
/// `CIMorphologyMaximum` and `CIColorMatrix` are stock Core Image filters (no third-party SDK).
/// Returns nil if any filter is unavailable, so callers propagate fail-closed rather than blending
/// with an unfeathered or leaky mask.
func featherOutward(_ mask: CIImage, radius: Double, config: RecognitionConfig, extent: CGRect) -> CIImage? {
    // Morphology and blur both read beyond the edge; clamp so the mask doesn't darken at the border.
    let clamped = mask.clampedToExtent()

    // 1. Grow the opaque core outward by the feather radius. The dilated margin is what the blur's
    //    inward spread will eat — the original covered region stays fully white underneath.
    guard let dilateFilter = CIFilter(name: "CIMorphologyMaximum", parameters: [
        kCIInputImageKey: clamped,
        kCIInputRadiusKey: max(radius, 0),
    ]), let dilated = dilateFilter.outputImage else { return nil }

    // 2. Feather the grown edge. The ramp now sits across the dilated margin, outside the face.
    let blurred = dilated
        .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(radius, 0)])

    // 3. Steep upward threshold: alpha' = alpha * slope + bias, clamped to [0,1], so any pixel at or
    //    above `maskOpaqueThreshold` becomes a hard 1.0. The covered core is pinned fully opaque and
    //    the soft ramp is pushed entirely into the grown margin. Slope is large for a near-step ramp
    //    that still leaves a thin feathered edge for a soft blend.
    let t = max(0.0001, min(0.9999, config.maskOpaqueThreshold))
    let slope = 1.0 / (1.0 - t)         // maps t -> 0 (just) and 1 -> well above 1, then clamps to 1
    let bias = -t * slope               // shifts the ramp so the threshold sits at alpha = 0
    guard let thresholdFilter = CIFilter(name: "CIColorMatrix", parameters: [
        kCIInputImageKey: blurred,
        "inputRVector": CIVector(x: slope, y: 0, z: 0, w: 0),
        "inputGVector": CIVector(x: 0, y: slope, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: slope, w: 0),
        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: slope),
        "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: bias),
    ]), let thresholded = thresholdFilter.outputImage else { return nil }

    // CIColorMatrix output is unclamped; clamp to [0,1] so over-driven values read as a solid 1.0.
    return thresholded
        .applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])
        .cropped(to: extent)
}
