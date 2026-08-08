import CoreImage
import CoreGraphics

/// Saved/review-path obscurer: blurs each face within a person-segmentation head cutout that
/// follows the real silhouette (hair included), feathered for a soft edge. Falls back to a
/// feathered ellipse, then ultimately the rectangle, if segmentation is unavailable.
///
/// Coverage safety: the final mask is the union (max) of the segmentation-head mask and the
/// feathered ellipse mask, so even an imperfect silhouette never leaves face pixels sharp - while
/// still following hair/silhouette wherever it extends past the ellipse.
///
/// Coordinates: `boxes` are top-left origin pixel rects; CoreImage is bottom-left origin (Y flip).
struct SegmentationObscurer: ImageObscuring {
    let segmenter: PersonSegmenting
    /// Whole-frame fallback used whenever the segmentation path can't complete (no silhouette, mask
    /// canvas fails, feather fails) — itself an ellipse obscurer, which never shrinks coverage.
    let fallbackObscurer: ImageObscuring
    /// The feathered ellipse whose mask is unioned with the silhouette on the success path, so faces
    /// stay fully covered even when the silhouette is imperfect (the coverage-safety pass).
    let coverageEllipse: EllipseObscurer

    // Shared tuning (blur scale/floor, feather scale/floor) lives in RecognitionConfig.
    let config: RecognitionConfig
    /// Head region grows the box upward for hair and slightly wider. These expansions are
    /// strategy-specific geometry, not shared tuning, so they stay here.
    var headTopExpand: Double = 0.40
    var headWidthExpand: Double = 0.10

    /// Extra full-res pixels of silhouette dilation ON TOP of the per-pixel-block worst case, as a safety
    /// margin against rounding in the upscale + the morphology kernel's own discretisation. Small (a couple
    /// of pixels) — it only ever grows coverage, so the cost is a hair more blur at the silhouette edge.
    var silhouetteDilationSafetyMargin: Double = 2.0

    /// A70 INSTRUMENTATION ONLY. Nil for every construction except the video render worker's, which hands one
    /// in so its diag line can split the per-frame obscure cost into segmentation / mask graph / rasterise.
    /// Nothing in the obscure decision reads it: every write below is a `+=` of elapsed seconds through
    /// `stageTimings?`, and a nil sink makes each one a single optional test. See `ObscureStageTimings`.
    let stageTimings: ObscureStageTimings?

    /// The outward dilation radius (full-res px) applied to the upscaled silhouette so it is a guaranteed
    /// SUPERSET of a full-res segmentation. Sized to the worst-case per-pixel block of the downscale the
    /// segmenter performs: when the still's longest side exceeds `PersonSegmenter.maxSegmentationLongestSide`
    /// the segmentation INPUT is shrunk by `scale = maxSegmentationLongestSide / longest`, so each low-res
    /// mask pixel covers `1/scale` full-res px and the upscaled edge can be off by up to that much. We grow by
    /// `ceil(1/scale)` + a safety margin. Returns 0 when the still is small enough that the segmenter does not
    /// downscale (the mask is already full-res — no dilation needed). Static + pure so the coverage test can
    /// drive it directly.
    static func silhouetteDilationRadius(imageWidth: CGFloat, imageHeight: CGFloat,
                                         maxLongestSide: CGFloat = PersonSegmenter.maxSegmentationLongestSide,
                                         safetyMargin: Double = 2.0) -> Double {
        let longest = max(imageWidth, imageHeight)
        guard longest > maxLongestSide else { return 0 }
        let scale = maxLongestSide / longest          // the segmenter's downscale factor (0 < scale < 1)
        let blockPx = (1.0 / scale).rounded(.up)      // worst-case full-res px per low-res mask pixel
        return Double(blockPx) + safetyMargin
    }

    init(segmenter: PersonSegmenting = PersonSegmenter(),
         fallbackObscurer: ImageObscuring = EllipseObscurer(),
         coverageEllipse: EllipseObscurer = EllipseObscurer(),
         config: RecognitionConfig = .default,
         stageTimings: ObscureStageTimings? = nil) {
        self.segmenter = segmenter
        self.fallbackObscurer = fallbackObscurer
        self.coverageEllipse = coverageEllipse
        self.config = config
        self.stageTimings = stageTimings
    }

    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
        // COVERAGE SAFETY for the downscaled segmentation (the burst-memory fix). The segmenter runs on a
        // downscaled INPUT to keep its working set small, so the upscaled mask is COARSE; the dilation radius
        // is sized from the still's dimensions so the dilated mask is a guaranteed superset of the full-res
        // one (see `silhouetteDilationRadius`). Production always derives the radius from the image size here.
        let dilation = Self.silhouetteDilationRadius(imageWidth: CGFloat(image.width),
                                                     imageHeight: CGFloat(image.height),
                                                     safetyMargin: silhouetteDilationSafetyMargin)
        return render(image, blurring: boxes, dilation: dilation, style: style, quality: quality)
    }

    /// The obscure render with an EXPLICIT silhouette-dilation radius. `obscure` derives the radius from the
    /// image size (production); the coverage test drives it directly to model the 12MP downscale at a small
    /// fixture size where the size-derived radius would be 0.
    private func render(_ image: CGImage, blurring boxes: [CGRect], dilation: Double,
                        style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
        guard !boxes.isEmpty else { return image }

        // Segmentation failed -> fall back (ellipse, which itself never shrinks coverage). The style
        // must survive the fallback chain — a segmentation failure must not silently change the look.
        //
        // A70: the segmenter runs a Vision request, so unlike everything below it this is EAGER and the
        // elapsed time here is real work. Measured on BOTH exits, so a clip whose segmentation keeps failing
        // still reports what the failing calls cost.
        let _s0 = CFAbsoluteTimeGetCurrent()
        let maybeSilhouette = segmenter.silhouetteMask(for: image)
        stageTimings?.addSegmentation(CFAbsoluteTimeGetCurrent() - _s0)
        guard let rawSilhouette = maybeSilhouette else {
            return fallbackObscurer.obscure(image, blurring: boxes, style: style, quality: quality)
        }

        // A70: from here down to `renderObscured` is CoreImage GRAPH CONSTRUCTION, which is LAZY — almost
        // nothing executes until the rasterise below. That is the point of splitting it out: if this number
        // is near zero and `rasterise` carries the whole cost, the split says so instead of leaving a 1178
        // ms/frame obscure as one opaque figure.
        //
        // `graphFallback` exists so the four fallback exits below stop this clock BEFORE the ellipse
        // obscurer runs — otherwise the fallback's own real work would be misattributed to graph building.
        // It is the same call with the same arguments those `return`s always made; only the timing line is
        // new. See `test_a70_obscureSplit_changesNoPixel`.
        let _g0 = CFAbsoluteTimeGetCurrent()
        func graphFallback() -> CGImage? {
            stageTimings?.addMaskGraph(CFAbsoluteTimeGetCurrent() - _g0)
            return fallbackObscurer.obscure(image, blurring: boxes, style: style, quality: quality)
        }
        let width = image.width, height = image.height
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let h = CGFloat(height)
        let base = CIImage(cgImage: image)

        // DILATE (grow outward) the upscaled silhouette by the worst-case per-pixel block size before use:
        // `CIMorphologyMaximum` grows the white region by the radius, which can ONLY add coverage, never
        // remove it. The result is a guaranteed SUPERSET of the full-res silhouette — coverage >= the full-res
        // mask, never less (the privacy invariant, asserted in SegmentationDownscaleCoverageTests). A radius
        // of 0 (the still was small enough not to be downscaled) leaves the silhouette untouched.
        let silhouette: CIImage
        if dilation > 0,
           let grown = CIFilter(name: "CIMorphologyMaximum", parameters: [
               kCIInputImageKey: rawSilhouette.clampedToExtent(),
               kCIInputRadiusKey: dilation,
           ])?.outputImage {
            silhouette = grown.cropped(to: extent)
        } else {
            silhouette = rawSilhouette
        }

        // Union of head-region rectangles (box grown upward for hair, slightly wider).
        guard var headRegions = MaskCanvas.black(extent: extent) else {
            return graphFallback()
        }
        let whiteFill = CIImage(color: .white)
        for box in boxes {
            let dw = box.width * headWidthExpand
            let dh = box.height * headTopExpand
            // Grow upward (toward crown). Top-left origin: smaller y is higher, so reduce minY.
            let grown = CGRect(x: box.minX - dw, y: box.minY - dh,
                               width: box.width + 2 * dw, height: box.height + dh)
            let ciRect = CGRect(x: grown.minX, y: h - grown.maxY, width: grown.width, height: grown.height)
            let white = whiteFill.cropped(to: ciRect.intersection(extent))
            headRegions = white.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: headRegions])
        }

        // Segmentation head mask = silhouette intersected with the head regions.
        let segMask = silhouette
            .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: headRegions])
            .cropped(to: extent)

        // Coverage safety: union with the feathered ellipse mask so faces are always fully covered.
        guard let ellipseMask = coverageEllipse.featheredEllipseMask(for: boxes, imageHeight: h, extent: extent) else {
            return graphFallback()
        }
        let union = segMask.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: ellipseMask])

        // Blur radius + feather both scale with the largest face; computed in one shared pass.
        let radii = obscureRadii(for: boxes, config: config)

        // Feather the combined mask OUTWARD ONLY for a soft blend that never erodes inward into the
        // head silhouette — the opaque core stays a hard 1.0 so no face pixels leak through a
        // translucent edge (see featherOutward). Fall back to the ellipse path if feathering fails.
        guard let mask = featherOutward(union, radius: radii.feather, config: config, extent: extent) else {
            return graphFallback()
        }

        // THE PLUGGABLE FILL (Obscure Styles v2): the style renders the layer the mask blends in;
        // the silhouette / head-region / union / outward-feather machinery above is unchanged.
        guard let fill = StyleFill.fillLayer(style: style, quality: quality, base: base,
                                             extent: extent, boxes: boxes, config: config) else {
            return graphFallback()
        }

        var composited = fill.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: base,
            kCIInputMaskImageKey: mask,
        ])

        if case .sticker(let glyph) = style, quality == .develop {
            let glyphImage = StickerGlyphLoader.cgImage(for: glyph)
            if glyphImage == nil {
                print("[Obscure] sticker glyph asset '\(StickerGlyphLoader.assetName(for: glyph))' missing — rendering fill-only (anonymity unaffected)")
            }
            composited = StyleFill.decorateSticker(over: composited, boxes: boxes,
                                                   glyphImage: glyphImage,
                                                   imageHeight: h, extent: extent)
        }
        // Heap-backed (not GPU/IOSurface-backed) so the render frees per photo instead of piling up across a
        // save burst — the burst-memory root-cause fix. See `renderObscured` in ObscurerSupport.
        //
        // A70: the graph clock stops HERE, and the rasterise clock starts — this call is where every lazy
        // filter above actually runs, plus the heap-backed copy.
        stageTimings?.addMaskGraph(CFAbsoluteTimeGetCurrent() - _g0)
        let _r0 = CFAbsoluteTimeGetCurrent()
        let rendered = renderObscured(composited, from: extent)
        stageTimings?.addRasterise(CFAbsoluteTimeGetCurrent() - _r0)
        return rendered
    }

    #if DEBUG
    /// TEST SEAM (coverage proof only): render with a FORCED silhouette-dilation radius, so the coverage test
    /// can model the 12MP downscale at a small fixture size — where the size-derived radius would be 0. Not
    /// used in production; `obscure` always derives the radius from the image size.
    func renderForCoverageTest(_ image: CGImage, blurring boxes: [CGRect], forcedDilation: Double) -> CGImage? {
        render(image, blurring: boxes, dilation: forcedDilation,
               style: AppSettings.storedObscureStyle(), quality: .develop)
    }
    #endif
}
