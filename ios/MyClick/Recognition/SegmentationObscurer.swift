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
        guard !boxes.isEmpty else { return image }

        // Segmentation failed -> fall back (ellipse, which itself never shrinks coverage).
        guard let silhouette = segmenter.silhouetteMask(for: image) else {
            return fallback.obscure(image, blurring: boxes)
        }

        let width = image.width, height = image.height
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let h = CGFloat(height)
        let base = CIImage(cgImage: image)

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

        let blurred = base.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radii.blur])
            .cropped(to: extent)

        let composited = blurred.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: base,
            kCIInputMaskImageKey: mask,
        ])
        return sharedObscurerContext.createCGImage(composited, from: extent)
    }
}
