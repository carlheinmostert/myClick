import CoreImage
import CoreGraphics
import Vision
import os

/// Produces a person-silhouette mask (white = person) for an image. The protocol lets tests inject
/// a fake; the real implementation runs Vision's person segmentation synchronously (one-shot still
/// path only - never per live frame).
protocol PersonSegmenting {
    /// Returns a person-silhouette mask (white = person) as a CIImage at the input image's size,
    /// or nil on any failure (caller falls back).
    func silhouetteMask(for image: CGImage) -> CIImage?
}

/// Real Vision implementation: VNGeneratePersonSegmentationRequest at .balanced quality.
///
/// MEMORY: the segmentation INPUT is downscaled so its longest side is at most
/// `maxSegmentationLongestSide` (the burst-memory fix). Running `VNGeneratePersonSegmentation` directly
/// on a full 12MP still gives Vision a large GPU/memory working set, and during a rapid-fire burst those
/// working sets stack up on top of the queued full-res originals and trip Jetsam. Segmenting a ~2MP
/// downscale of the still cuts that working set dramatically; the returned mask is then scaled back up to
/// the FULL input size, so the SAVED photo and every downstream composite stay full-resolution — only the
/// segmentation INPUT shrinks. A coarse mask is acceptable here ONLY because the caller
/// (`SegmentationObscurer`) DILATES it before use, so the upscaled-coarse mask can only ever cover MORE
/// than a full-res mask would, never expose a sliver that was covered before (see `maskDilationForDownscale`).
struct PersonSegmenter: PersonSegmenting {
    /// The longest side (px) the segmentation INPUT is downscaled to before Vision runs. ~1536 keeps the
    /// input at or under ~2MP at 4:3 (1536 x 1152 = 1.77MP), which is plenty of silhouette detail once the
    /// caller dilates the upscaled mask. Smaller = less memory but a coarser silhouette; this is the named
    /// knob. A still already at or below this is segmented as-is (no upscale of a small input).
    static let maxSegmentationLongestSide: CGFloat = 1536

    private static let log = Logger(subsystem: "camera.myclick", category: "PersonSegmenter")

    func silhouetteMask(for image: CGImage) -> CIImage? {
        let fullW = CGFloat(image.width), fullH = CGFloat(image.height)
        guard fullW > 0, fullH > 0 else { return nil }

        // Downscale the INPUT so its longest side is at most `maxSegmentationLongestSide`. The mask is
        // produced from this smaller image and scaled back up to the full size below — the saved photo and
        // the composite are untouched, only Vision's working set shrinks. A no-op when already small enough.
        let longest = max(fullW, fullH)
        let inputImage: CGImage
        if longest > Self.maxSegmentationLongestSide {
            let scale = Self.maxSegmentationLongestSide / longest
            let dw = max(1, Int((fullW * scale).rounded()))
            let dh = max(1, Int((fullH * scale).rounded()))
            guard let down = Self.downscale(image, toWidth: dw, height: dh) else { return nil }
            inputImage = down
        } else {
            inputImage = image
        }

        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8

        let handler = VNImageRequestHandler(cgImage: inputImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            // Fail-closed: the caller obscures the whole frame when this returns nil. Log first so a
            // Vision failure (unsupported pixel format, hardware/thermal, model unavailable) is visible
            // in Console.app instead of silently manifesting as "everything obscured" field reports.
            Self.log.error("Vision person segmentation failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let result = request.results?.first else { return nil }

        // The mask buffer is at the model's resolution; scale it up to the FULL input image's size (not the
        // downscaled input's size) so the mask lines up with the full-resolution composite.
        let maskImage = CIImage(cvPixelBuffer: result.pixelBuffer)
        let me = maskImage.extent
        guard me.width > 0, me.height > 0 else { return nil }
        let scaled = maskImage.transformed(
            by: CGAffineTransform(scaleX: fullW / me.width, y: fullH / me.height))
        return scaled.cropped(to: CGRect(x: 0, y: 0, width: fullW, height: fullH))
    }

    /// Plain-CoreGraphics downscale of a CGImage to an exact pixel size. Used only to shrink the
    /// segmentation INPUT; the result is fed to Vision and then discarded, so a CIContext is overkill.
    /// Returns nil if the bitmap context can't be created (caller falls back to the ellipse path).
    private static func downscale(_ image: CGImage, toWidth tw: Int, height th: Int) -> CGImage? {
        guard tw > 0, th > 0,
              let ctx = makeBitmapContext(width: tw, height: th, space: CGColorSpaceCreateDeviceRGB())
        else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: tw, height: th))
        return ctx.makeImage()
    }
}
