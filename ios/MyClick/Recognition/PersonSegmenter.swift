import CoreImage
import CoreGraphics
import Vision

/// Produces a person-silhouette mask (white = person) for an image. The protocol lets tests inject
/// a fake; the real implementation runs Vision's person segmentation synchronously (one-shot still
/// path only - never per live frame).
protocol PersonSegmenting {
    /// Returns a person-silhouette mask (white = person) as a CIImage at the input image's size,
    /// or nil on any failure (caller falls back).
    func silhouetteMask(for image: CGImage) -> CIImage?
}

/// Real Vision implementation: VNGeneratePersonSegmentationRequest at .balanced quality.
struct PersonSegmenter: PersonSegmenting {
    func silhouetteMask(for image: CGImage) -> CIImage? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let result = request.results?.first else { return nil }

        // The mask buffer is at the model's resolution; scale it up to the input image's size.
        let maskImage = CIImage(cvPixelBuffer: result.pixelBuffer)
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let me = maskImage.extent
        guard me.width > 0, me.height > 0 else { return nil }
        let scaled = maskImage.transformed(
            by: CGAffineTransform(scaleX: w / me.width, y: h / me.height))
        return scaled.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }
}
