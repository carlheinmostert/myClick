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
    let fallback: ImageObscuring
    var ellipse: EllipseObscurer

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
         fallback: ImageObscuring = EllipseObscurer(),
         ellipse: EllipseObscurer = EllipseObscurer(),
         config: RecognitionConfig = .default) {
        self.segmenter = segmenter
        self.fallback = fallback
        self.ellipse = ellipse
        self.config = config
    }

    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? {
        // COVERAGE SAFETY for the downscaled segmentation (the burst-memory fix). The segmenter runs on a
        // downscaled INPUT to keep its working set small, so the upscaled mask is COARSE; the dilation radius
        // is sized from the still's dimensions so the dilated mask is a guaranteed superset of the full-res
        // one (see `silhouetteDilationRadius`). Production always derives the radius from the image size here.
        let dilation = Self.silhouetteDilationRadius(imageWidth: CGFloat(image.width),
                                                     imageHeight: CGFloat(image.height),
                                                     safetyMargin: silhouetteDilationSafetyMargin)
        return render(image, blurring: boxes, dilation: dilation)
    }

    /// The padded union rect (CoreImage / bottom-left coords) that contains EVERY pixel the final mask can
    /// cover, with margin for the outward feather and the gaussian blur's sampling spread. Cropping the blur
    /// to this rect is the burst-memory fix: CIGaussianBlur's working set is proportional to the area it runs
    /// on, so shrinking it from the whole 12MP frame to just the obscured region cuts the peak allocation.
    ///
    /// WHY THIS RECT IS A GUARANTEED SUPERSET OF THE MASK (the privacy invariant):
    ///   - The seg head mask is `silhouette ∩ headRegions`, so it can NEVER extend beyond the union of the
    ///     per-box head-region rectangles (`headTopExpand`/`headWidthExpand`). The silhouette's own (possibly
    ///     larger, dilated) bounding box is irrelevant where it falls outside the head regions — it's clipped
    ///     to black there. We still fold `dilation` into the pad as defence-in-depth.
    ///   - The ellipse mask can never extend beyond the union of the per-box ellipse rectangles
    ///     (`EllipseObscurer.widthExpand`/`heightExpand`), which grow DOWNWARD where the head region does not.
    ///   - `featherOutward` then grows the union OUTWARD by `feather` (morphology dilate + blur). We pad by
    ///     `feather` to keep that growth inside the crop.
    ///   - `CIGaussianBlur` at `blur` samples neighbours ~3σ out; we pad by a few × `blur` so the blurred
    ///     pixels INSIDE the masked region sample real image content, not the crop's clamped edge — making the
    ///     localized blur pixel-identical (within tolerance) to blurring the whole frame.
    /// The result is intersected with the image extent, so a face touching/exceeding the edge clamps in-bounds.
    /// Returns nil only if `boxes` is empty (callers early-return before that).
    static func paddedUnionRect(boxes: [CGRect], imageWidth width: Int, imageHeight height: Int,
                                dilation: Double, blur: Double, feather: Double,
                                headTopExpand: Double, headWidthExpand: Double,
                                ellipseWidthExpand: Double, ellipseHeightExpand: Double) -> CGRect? {
        guard !boxes.isEmpty else { return nil }
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let h = CGFloat(height)
        var union: CGRect? = nil
        func fold(_ topLeftRect: CGRect) {
            // Flip top-left-origin rect to CoreImage bottom-left to match `extent`.
            let ci = CGRect(x: topLeftRect.minX, y: h - topLeftRect.maxY,
                            width: topLeftRect.width, height: topLeftRect.height)
            union = union.map { $0.union(ci) } ?? ci
        }
        for box in boxes {
            // Head-region rect: grown upward (crown) and slightly wider. Matches the headRegions geometry below.
            let dwH = box.width * headWidthExpand
            let dhH = box.height * headTopExpand
            fold(CGRect(x: box.minX - dwH, y: box.minY - dhH,
                        width: box.width + 2 * dwH, height: box.height + dhH))
            // Ellipse rect: grown outward all sides (incl. downward). Matches EllipseObscurer's grown box.
            let dwE = box.width * ellipseWidthExpand
            let dhE = box.height * ellipseHeightExpand
            fold(box.insetBy(dx: -dwE, dy: -dhE))
        }
        guard let core = union else { return nil }
        // Pad outward by everything that can grow the mask or the blur's sampling reach beyond `core`.
        // `feather` covers featherOutward's outward growth; `3 * blur` covers the gaussian's ~3σ sampling so
        // the in-region blurred pixels match the full-frame blur; `dilation` is defence-in-depth on the
        // silhouette coarsening (already bounded by the head regions, but cheap to add).
        let pad = max(0, feather) + 3 * max(0, blur) + max(0, dilation)
        let padded = core.insetBy(dx: -pad, dy: -pad)
        let clamped = padded.intersection(extent).integral
        // Empty intersection should be impossible (boxes overlap the image in practice), but fail safe to the
        // full extent rather than an empty crop, which would blur nothing.
        return clamped.isEmpty ? extent : clamped
    }

    /// The obscure render with an EXPLICIT silhouette-dilation radius. `obscure` derives the radius from the
    /// image size (production); the coverage test drives it directly to model the 12MP downscale at a small
    /// fixture size where the size-derived radius would be 0.
    ///
    /// `localizeBlur` (DEBUG-only test seam) selects the cheap localized-crop path (production default) vs the
    /// legacy full-image blur, so the differential test can prove the two produce the same masked pixels.
    private func render(_ image: CGImage, blurring boxes: [CGRect], dilation: Double,
                        localizeBlur: Bool = true) -> CGImage? {
        guard !boxes.isEmpty else { return image }

        // Segmentation failed -> fall back (ellipse, which itself never shrinks coverage).
        guard let rawSilhouette = segmenter.silhouetteMask(for: image) else {
            return fallback.obscure(image, blurring: boxes)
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
            return fallback.obscure(image, blurring: boxes)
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
        guard let ellipseMask = ellipse.featheredEllipseMask(for: boxes, imageHeight: h, extent: extent) else {
            return fallback.obscure(image, blurring: boxes)
        }
        let union = segMask.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: ellipseMask])

        // Blur radius + feather both scale with the largest face; computed in one shared pass.
        let radii = obscureRadii(for: boxes, config: config)

        // Feather the combined mask OUTWARD ONLY for a soft blend that never erodes inward into the
        // head silhouette — the opaque core stays a hard 1.0 so no face pixels leak through a
        // translucent edge (see featherOutward). Fall back to the ellipse path if feathering fails.
        guard let mask = featherOutward(union, radius: radii.feather, config: config, extent: extent) else {
            return fallback.obscure(image, blurring: boxes)
        }

        // LOCALIZED BLUR (the burst-memory fix). Crop the gaussian to the padded union of the obscured
        // region(s) instead of blurring the whole 12MP frame. The crop is a guaranteed superset of the mask
        // (see `paddedUnionRect`), so coverage is identical; only the blur intermediate shrinks. Outside the
        // crop the blurred image has no pixels, but the mask is 0 there too, so `CIBlendWithMask` returns the
        // untouched `base` — the output stays full-resolution and byte-identical outside the masked region.
        //
        // We still blur `base.clampedToExtent()` (clamp BEFORE cropping the input) so the gaussian samples the
        // image's real edge pixels at the frame border; cropping the OUTPUT to the region is what bounds cost.
        let blurRegion: CGRect
        if localizeBlur,
           let region = Self.paddedUnionRect(boxes: boxes, imageWidth: width, imageHeight: height,
                                             dilation: dilation, blur: radii.blur, feather: radii.feather,
                                             headTopExpand: headTopExpand, headWidthExpand: headWidthExpand,
                                             ellipseWidthExpand: ellipse.widthExpand,
                                             ellipseHeightExpand: ellipse.heightExpand) {
            blurRegion = region
        } else {
            blurRegion = extent   // legacy full-image path (test seam / paranoia fallback)
        }

        let blurred = base.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radii.blur])
            .cropped(to: blurRegion)

        let composited = blurred.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: base,
            kCIInputMaskImageKey: mask,
        ])
        // Render the FULL extent: the saved photo stays full-resolution. The blend is `base` everywhere the
        // localized blur didn't touch, so this is the same full-res output, just produced with a smaller blur.
        return sharedObscurerContext.createCGImage(composited, from: extent)
    }

    #if DEBUG
    /// TEST SEAM (coverage proof only): render with a FORCED silhouette-dilation radius, so the coverage test
    /// can model the 12MP downscale at a small fixture size — where the size-derived radius would be 0. Not
    /// used in production; `obscure` always derives the radius from the image size.
    func renderForCoverageTest(_ image: CGImage, blurring boxes: [CGRect], forcedDilation: Double) -> CGImage? {
        render(image, blurring: boxes, dilation: forcedDilation)
    }

    /// TEST SEAM (differential proof only): render via either the production LOCALIZED-crop blur path or the
    /// legacy FULL-image blur path, so a test can assert the two produce the same masked pixels. `obscure`
    /// always uses the localized path; this seam exists purely to compare against the old behaviour.
    func renderForBlurPathTest(_ image: CGImage, blurring boxes: [CGRect],
                               dilation: Double, localizeBlur: Bool) -> CGImage? {
        render(image, blurring: boxes, dilation: dilation, localizeBlur: localizeBlur)
    }
    #endif
}
