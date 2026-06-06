import Vision
import CoreGraphics
import Accelerate

/// Image-derived capture-quality scoring. Lives in RecognitionKit so the live app and the test
/// bench compute the IDENTICAL number for the same input (capture-quality design §9, Refs #42).
///
/// The headline `faceCaptureQuality` is Apple's purpose-built `0...1` "is this face crop usable"
/// value, derived from blur, exposure, occlusion, expression and pose together. `sharpness` is a
/// cheap debug sub-signal only.
public struct CaptureQualityScorer {
    public init() {}

    /// Apple's `VNDetectFaceCaptureQualityRequest`. Runs the request on `image` and returns the
    /// `faceCaptureQuality` (`0...1`) of the LARGEST detected face. Returns `nil` when Vision finds
    /// no face or does not populate a quality value (e.g. the Simulator, which has no real signal),
    /// so the caller can store the `-1` "unknown" sentinel rather than a fabricated score.
    public func faceCaptureQuality(_ image: CGImage) -> Double? {
        let request = VNDetectFaceCaptureQualityRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let faces = request.results, !faces.isEmpty else { return nil }
        // Largest face by bounding-box area (boxes are normalised, so area ranks size directly).
        let largest = faces.max { a, b in
            a.boundingBox.width * a.boundingBox.height < b.boundingBox.width * b.boundingBox.height
        }
        guard let quality = largest?.faceCaptureQuality else { return nil }
        return Double(quality)
    }

    /// A lightweight focus proxy: the variance of a Laplacian-style high-frequency response over a
    /// downscaled grayscale of `image`. Higher = more high-frequency energy = sharper. Cheap on
    /// purpose (this is a debug sub-signal, not the headline). Returns `0` if the image cannot be
    /// read into a buffer.
    public func sharpness(_ image: CGImage) -> Double {
        // Downscale to a small fixed width to keep this cheap and resolution-independent.
        let targetW = 96
        let scale = Double(targetW) / Double(max(image.width, 1))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))

        // 8-bit single-channel (grayscale) context.
        let bytesPerRow = w
        var gray = [UInt8](repeating: 0, count: bytesPerRow * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = gray.withUnsafeMutableBytes({ ptr -> CGContext? in
            CGContext(data: ptr.baseAddress,
                      width: w, height: h,
                      bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        guard w >= 3, h >= 3 else { return 0 }

        // Float copy for the convolution.
        var fpix = [Float](repeating: 0, count: w * h)
        vDSP_vfltu8(gray, 1, &fpix, 1, vDSP_Length(w * h))

        // 3x3 Laplacian kernel (high-pass): centre 8, neighbours -1. Response energy variance is the
        // classic "variance of Laplacian" focus measure.
        let laplacian: [Float] = [
            -1, -1, -1,
            -1,  8, -1,
            -1, -1, -1,
        ]
        var response = [Float](repeating: 0, count: w * h)
        vDSP_imgfir(fpix, vDSP_Length(h), vDSP_Length(w), laplacian, &response, 3, 3)

        // Variance of the response = mean of squares - square of mean.
        var mean: Float = 0
        vDSP_meanv(response, 1, &mean, vDSP_Length(w * h))
        var meanSq: Float = 0
        vDSP_measqv(response, 1, &meanSq, vDSP_Length(w * h))
        let variance = Double(meanSq) - Double(mean) * Double(mean)
        return max(0, variance)
    }

    /// The average brightness of `image`, normalised to `0...1`, computed over a downscaled grayscale
    /// copy. A cheap "is the scene bright enough" proxy that backs the "Find more light" guidance hint.
    /// Image-derived (it belongs alongside the other scorer signals, so the app and bench agree). Returns
    /// `0` if the image cannot be read into a buffer.
    public func meanLuminance(_ image: CGImage) -> Double {
        // Downscale to a small fixed width: average brightness is resolution-independent, so a tiny
        // grayscale copy is plenty and keeps this cheap enough to run on the live throttle.
        let targetW = 64
        let scale = Double(targetW) / Double(max(image.width, 1))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))

        let bytesPerRow = w
        var gray = [UInt8](repeating: 0, count: bytesPerRow * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = gray.withUnsafeMutableBytes({ ptr -> CGContext? in
            CGContext(data: ptr.baseAddress,
                      width: w, height: h,
                      bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        guard w * h > 0 else { return 0 }
        var fpix = [Float](repeating: 0, count: w * h)
        vDSP_vfltu8(gray, 1, &fpix, 1, vDSP_Length(w * h))
        var mean: Float = 0
        vDSP_meanv(fpix, 1, &mean, vDSP_Length(w * h))
        // 8-bit grayscale 0...255 -> 0...1.
        return min(1, max(0, Double(mean) / 255.0))
    }
}
