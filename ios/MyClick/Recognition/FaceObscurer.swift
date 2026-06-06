import CoreImage
import CoreGraphics

protocol ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage?
}

/// Gaussian-blurs the given face regions (top-left pixel coords) and returns a new image.
/// Everything outside the boxes is preserved byte-for-byte: we draw the original first,
/// then over-draw only the blurred face patches. Fail-closed is the caller's responsibility
/// (it passes every box it could not positively confirm as a match).
struct FaceObscurer {
    // Tuning (blur radius scaling + floor) is shared across all obscurers via RecognitionConfig:
    // full-resolution faces can be 400+ px wide, so the blur scales with face width rather than
    // using a fixed radius that would be visibly insufficient. Defaulted so existing call sites
    // (FaceObscurer()) keep compiling unchanged.
    let config: RecognitionConfig

    init(config: RecognitionConfig = .default) {
        self.config = config
    }

    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? {
        guard !boxes.isEmpty else { return image }
        let width = image.width, height = image.height
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

        // Lay down the original untouched.
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Both CoreImage and CGContext use a bottom-left origin; FaceBox is top-left. Flip Y once.
        let base = CIImage(cgImage: image)
        let h = CGFloat(height)
        for box in boxes {
            let radius = max(config.minBlurRadius, Double(box.width) * config.blurScale)
            let ciBox = CGRect(x: box.minX, y: h - box.maxY, width: box.width, height: box.height)
            let blurred = base
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: ciBox)
            guard let patch = sharedObscurerContext.createCGImage(blurred, from: ciBox) else { continue }
            ctx.draw(patch, in: ciBox)
        }
        return ctx.makeImage()
    }
}

extension FaceObscurer: ImageObscuring {}
