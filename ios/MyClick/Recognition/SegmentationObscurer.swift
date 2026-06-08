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

    var blurScale: Double = 0.6
    var minRadius: Double = 8
    /// Head region grows the box upward for hair and slightly wider.
    var headTopExpand: Double = 0.40
    var headWidthExpand: Double = 0.10
    var featherScale: Double = 0.12
    var minFeather: Double = 3

    init(segmenter: PersonSegmenting = PersonSegmenter(),
         fallback: ImageObscuring = EllipseObscurer(),
         ellipse: EllipseObscurer = EllipseObscurer()) {
        self.segmenter = segmenter
        self.fallback = fallback
        self.ellipse = ellipse
    }

    private let ciContext = CIContext(options: [.workingColorSpace: NSNull()])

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

        // Cache the largest box width — used for both feather radius and blur radius below.
        let maxBoxWidth = boxes.map { Double($0.width) }.max() ?? minRadius

        // Feather the combined mask for a soft blend.
        let maxFeather = max(minFeather, maxBoxWidth * featherScale)
        let mask = union.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: maxFeather])
            .cropped(to: extent)

        let radius = max(minRadius, maxBoxWidth * blurScale)
        let blurred = base.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: extent)

        let composited = blurred.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: base,
            kCIInputMaskImageKey: mask,
        ])
        return ciContext.createCGImage(composited, from: extent)
    }
}
