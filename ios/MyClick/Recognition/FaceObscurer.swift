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
    // Full-resolution faces can be 400+ px wide; a fixed radius would be visibly insufficient.
    // Scale the blur with face width so large faces are genuinely obscured at any capture resolution.
    var blurScale: Double = 0.6
    var minRadius: Double = 8
    // Preserve colours: no working-colour-space conversion of untouched pixels.
    private let ciContext = CIContext(options: [.workingColorSpace: NSNull()])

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
            let radius = max(minRadius, Double(box.width) * blurScale)
            let ciBox = CGRect(x: box.minX, y: h - box.maxY, width: box.width, height: box.height)
            let blurred = base
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: ciBox)
            guard let patch = ciContext.createCGImage(blurred, from: ciBox) else { continue }
            ctx.draw(patch, in: ciBox)
        }
        return ctx.makeImage()
    }
}

extension FaceObscurer: ImageObscuring {}
