import CoreImage
import CoreGraphics
import Foundation

/// Shared infrastructure for the two live obscurers (`EllipseObscurer` — the live viewfinder path —
/// and `SegmentationObscurer` — the capture/save path). Kept in one place so the resource and the
/// duplicated math live together.

/// The obscure contract every obscurer conforms to: render the given face regions (top-left pixel
/// coords) in the given STYLE at the given render QUALITY, and return a new image. Everything
/// outside the boxes is preserved byte-for-byte. An empty box set returns the input unchanged.
/// Fail-closed is the caller's responsibility (it passes every box it could not positively confirm
/// as a match). The style is the FILL only (Obscure Styles v2): the mask / feather / decision
/// machinery is identical across styles.
protocol ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage?

    /// A70 INSTRUMENTATION ONLY — where an obscurer accumulates its internal stage timings, or nil if it
    /// does not keep any. Nothing about the obscure decision reads this, and nothing may ever start to: it
    /// exists so the video render's diag line can say WHERE the per-frame obscure cost went, on a path that
    /// is 56% of the render budget and was entirely opaque.
    ///
    /// A PROTOCOL REQUIREMENT WITH A DEFAULT, not an extension-only property, and that distinction is
    /// load-bearing: the render worker holds an `ImageObscuring` EXISTENTIAL, and a property that lives only
    /// in an extension dispatches statically to the default — it would read nil for every obscurer forever
    /// and the measurement would silently be of nothing. Conformers that keep no timings inherit the nil
    /// below and are untouched.
    var stageTimings: ObscureStageTimings? { get }
}

extension ImageObscuring {
    /// The default: this obscurer keeps no stage timings. Only `SegmentationObscurer` overrides it, and only
    /// when a caller hands it a sink.
    var stageTimings: ObscureStageTimings? { nil }
}

/// A70 — WHERE ONE OBSCURE CALL'S TIME WENT, accumulated across a whole render.
///
/// Three stages, and the split is not the one it looks like, which is the entire reason it is worth
/// measuring rather than reasoning about:
///
///   * `segmentation` — `PersonSegmenter.silhouetteMask`. A Vision request, so it runs EAGERLY and this is
///     real elapsed work.
///   * `maskGraph` — building the dilate / head-region / union / feather / fill chain. CoreImage is LAZY, so
///     this is graph CONSTRUCTION only and is expected to be near zero. A large number here would itself be
///     the finding.
///   * `rasterise` — `renderObscured`, which is where the whole lazy graph above actually executes, plus the
///     heap-backed copy. Expect this to carry nearly all of what `maskGraph` looks like it should cost.
///
/// Reference type on purpose: `SegmentationObscurer` is a struct copied by value into the worker, and a
/// value-typed counter would be written into a copy nobody reads. `@unchecked Sendable` with a lock rather
/// than an unguarded box, because the obscurer is handed across queue boundaries; three uncontended lock
/// acquisitions per frame against a ~1178 ms/frame obscure is unmeasurable.
final class ObscureStageTimings: @unchecked Sendable {
    private let lock = NSLock()
    private var _segmentation = 0.0
    private var _maskGraph = 0.0
    private var _rasterise = 0.0

    var segmentation: Double { lock.lock(); defer { lock.unlock() }; return _segmentation }
    var maskGraph: Double { lock.lock(); defer { lock.unlock() }; return _maskGraph }
    var rasterise: Double { lock.lock(); defer { lock.unlock() }; return _rasterise }

    func addSegmentation(_ seconds: Double) { lock.lock(); _segmentation += seconds; lock.unlock() }
    func addMaskGraph(_ seconds: Double) { lock.lock(); _maskGraph += seconds; lock.unlock() }
    func addRasterise(_ seconds: Double) { lock.lock(); _rasterise += seconds; lock.unlock() }

    /// Zero the accumulators. The video worker owns ONE obscurer across every clip it renders, so a render
    /// that did not reset would report the sum of every clip since launch and the per-frame split would be
    /// meaningless.
    func reset() {
        lock.lock()
        _segmentation = 0; _maskGraph = 0; _rasterise = 0
        lock.unlock()
    }
}

extension ImageObscuring {
    /// App-default convenience: the STORED app-default style at develop quality. Every pre-styles
    /// call site keeps compiling through this and now renders the app default (factory: mosaic
    /// square — the retired Gaussian is unreachable).
    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? {
        obscure(image, blurring: boxes, style: AppSettings.storedObscureStyle(), quality: .develop)
    }

    /// Explicit-style convenience at develop quality (the Light Table / capture / Mode B form).
    func obscure(_ image: CGImage, blurring boxes: [CGRect], style: ObscureStyle) -> CGImage? {
        obscure(image, blurring: boxes, style: style, quality: .develop)
    }
}

/// Create an 8-bit premultiplied-last RGBA bitmap `CGContext` for `width`x`height` in the given
/// colour space. This is the one CPU-bitmap-context recipe the obscure path uses in two places —
/// `MaskCanvas.black` (opaque black mask base) and `cpuBackedCopy` (heap-backed render copy) — so the
/// pixel format (`bitsPerComponent: 8`, `bytesPerRow: 0` auto-stride, `premultipliedLast`) lives here
/// once. The colour space is the caller's choice and stays at the call site (mask base uses device
/// RGB; the copy prefers the source image's space), so unifying the constructor changes no output bytes.
/// Returns nil if the context can't be built — callers decide how to fail.
func makeBitmapContext(width w: Int, height h: Int, space: CGColorSpace) -> CGContext? {
    guard w > 0, h > 0 else { return nil }
    return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
}

/// One `CIContext` reused by every obscurer. Apple recommends creating a `CIContext` once and
/// reusing it — three separate instances (one per obscurer) miss GPU-resource sharing for no benefit.
/// `.workingColorSpace: NSNull()` preserves colours: no working-colour-space conversion of pixels.
/// `.cacheIntermediates: false` (burst CoreImage leak fix): each obscure is a one-shot full-res render that
/// reuses nothing, so CoreImage's default intermediate cache only accumulates across a burst (the device VM
/// breakdown named "CoreImage" as the ~2 GB stuck pile). Disabling it stops the accumulation at the source —
/// belt-and-braces with the per-capture `clearCaches()` in the pocket-writer.
///
/// SIMULATOR ONLY — software renderer. The Simulator's Metal render destination has a far lower memory
/// ceiling than a real GPU: a full-frame obscure of a 24MP import (4284x5712) needs ~274 MB in one render
/// and CoreImage refuses it ("Failed to render part of the image because memory requirement of 274250944
/// too big"), returning a CGImage of the right dimensions filled with BLACK. That is a silently blank
/// developed photo — measured at mean 0.00 / stddev 0.00 luminance by `ModeBImportDiagnosticTests`. The
/// software renderer has no such ceiling, so the Simulator gets real pixels and the A-B rig can assert on
/// what it renders. Gated at RUNTIME on `DeviceEnvironment.isSimulator` (never a compile-time flag, so the
/// device binary carries the same code path): on hardware the Metal-backed context is untouched, which is
/// the whole point of the burst-memory work documented below.
let sharedObscurerContext = CIContext(options: [.workingColorSpace: NSNull(),
                                                .cacheIntermediates: false,
                                                .useSoftwareRenderer: DeviceEnvironment.isSimulator])

/// BURST-MEMORY ROOT-CAUSE FIX (the GPU/IOSurface accumulator). `sharedObscurerContext.createCGImage` is
/// Metal-backed, so the obscured render it returns is an **IOSurface/GPU-backed** CGImage — its ~48 MB live in
/// GPU memory (the `CoreImage` + `IOSurface` VM categories), NOT the malloc heap. Across a rapid-fire save burst
/// the live path reads that surface several times (encode the render, encode the original, draw the thumbnail)
/// and nothing returns the surface per photo, so they pile up resident while malloc stays flat — the exact
/// device signature (CoreImage ~1.7 GB + IOSurface ~1.2 GB, malloc ~50 MB), and the reason `.cacheIntermediates:
/// false` + `clearCaches()` cannot help (those own intermediate scratch, never the live OUTPUT image).
///
/// `renderObscured` renders the composited obscured CIImage and then COPIES it into caller-owned heap memory
/// (a CPU `CGContext`), returning the heap-backed copy so the GPU IOSurface frees the instant the rendered
/// image goes out of scope. The copy is colorimetric (pixel-identical) and fail-closed-preserving (nil still
/// propagates), and it only ever carries the already-OBSCURED image — never the raw original, nothing to disk.
/// Cost: one transient ~48 MB malloc bitmap per photo (proven bounded + drainable here) in place of a pinned
/// IOSurface. The `-ObscurerGPUBacked` launch arg (DEBUG only) forces the old IOSurface path so the
/// `-CaptureBurstProbe` A/B split can reproduce the climb and prove the CPU copy is what flattens it.
#if DEBUG
let obscurerForceGPUBacked = ProcessInfo.processInfo.arguments.contains("-ObscurerGPUBacked")
#else
let obscurerForceGPUBacked = false
#endif

/// Render a composited obscured `CIImage` to a HEAP-backed `CGImage` (the burst-memory fix). See the note above.
/// Returns nil only when the render itself fails (fail-closed — the caller never surfaces the clear input).
func renderObscured(_ ci: CIImage, from rect: CGRect) -> CGImage? {
    guard let gpu = sharedObscurerContext.createCGImage(ci, from: rect) else { return nil }
    if obscurerForceGPUBacked { return gpu }
    return cpuBackedCopy(gpu)
}

/// Copy a (possibly IOSurface/GPU-backed) `CGImage` into a fresh HEAP-backed one via a CPU `CGContext` draw.
/// The draw is colorimetric, so the pixels are identical; the returned image's backing store is malloc, so it
/// frees deterministically per photo instead of pinning a GPU IOSurface. Uses the source image's own colour
/// space when it has one (no colour shift on the saved render) and falls back to device RGB. Returns the input
/// unchanged only if a context cannot be built — never silently drops coverage.
func cpuBackedCopy(_ image: CGImage) -> CGImage {
    // Obscure-cost probe TIMING BRACKET ONLY (the live viewfinder's `heapCopy` bucket — the second
    // full-frame CPU bitmap on the same frame). Thread-identity armed: calls from the capture / render /
    // Mode B paths on other queues record nothing (see `ObscureCostProbe`). Output bytes unchanged.
    #if DEBUG || MYCLICK_DEVELOPER
    let probeStart = ObscureCostProbe.shared.stageStartIfArmed()
    defer { ObscureCostProbe.shared.recordHeapCopy(startedAt: probeStart) }
    #endif
    let w = image.width, h = image.height
    let space = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = makeBitmapContext(width: w, height: h, space: space)
            ?? makeBitmapContext(width: w, height: h, space: CGColorSpaceCreateDeviceRGB())
    else { return image }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage() ?? image
}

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
