import CoreGraphics
import Accelerate

/// Pure, deterministic frame-quality scoring for enrolment harvesting.
///
/// The continuous-harvest enrolment flow never asks the user to hold still; instead it watches the
/// live feed and only captures a slot from a frame that clears this gate. The gate answers three
/// questions about a single detected face, all from the image alone (no model, no network, no disk):
///
///   1. Is the face large enough that a 112x112 embedding crop will not be upscaled garbage?
///   2. Is the crop sharp enough (not motion-blurred mid-turn)?
///   3. (single-face / face-present checks live in the caller, which has the detection array.)
///
/// `sharpness(of:)` is the variance of a Laplacian-filtered, downsampled luma image — the standard
/// "variance of Laplacian" focus measure. Higher = more high-frequency detail = sharper. A blurry
/// frame has little high-frequency content, so its Laplacian variance is low. The absolute value is
/// resolution- and content-dependent, which is why `minSharpness` is a device-tunable constant rather
/// than a universal truth — it is tuned on a real device with Carl against real faces.
///
/// Everything here is pure given a CGImage, so it is unit-testable without a camera: a flat image
/// scores ~0 sharpness; a high-contrast checkerboard scores high.
public struct FaceQualityGate: Sendable {

    // MARK: Tunables (device-tuned with Carl; see docs/enrolment-continuous-harvest-design.md)

    /// Minimum face-rect short side, as a fraction of the frame's short side. Below this the face is
    /// too small for a faithful 112x112 embedding crop. ~0.18 = the face spans at least ~18% of the
    /// frame — comfortably arm's-length, not a distant figure.
    // TODO(tune-on-device): minimum face size fraction; tuned with Carl on a real device.
    public var minFaceFraction: Double

    /// Minimum variance-of-Laplacian focus measure for the face crop. Below this the crop is treated
    /// as motion-blurred or out of focus and the frame is silently skipped (no garbage capture).
    /// Resolution/content-dependent — MUST be tuned on device; the simulator has no real face feed.
    // TODO(tune-on-device): sharpness floor; tuned with Carl on a real device.
    public var minSharpness: Double

    /// Long edge the face crop is downsampled to before the Laplacian. Keeps the focus measure cheap
    /// and roughly scale-invariant frame to frame so `minSharpness` means the same thing regardless of
    /// how close the subject is.
    public var sharpnessSampleEdge: Int

    public init(minFaceFraction: Double = 0.18,
                minSharpness: Double = 8.0,
                sharpnessSampleEdge: Int = 96) {
        self.minFaceFraction = minFaceFraction
        self.minSharpness = minSharpness
        self.sharpnessSampleEdge = sharpnessSampleEdge
    }

    /// Whether a detected face rect is large enough in its frame to harvest. Pure geometry.
    public func faceIsLargeEnough(faceRect: CGRect, frameSize: CGSize) -> Bool {
        let frameShort = min(frameSize.width, frameSize.height)
        guard frameShort > 0 else { return false }
        let faceShort = min(faceRect.width, faceRect.height)
        return Double(faceShort / frameShort) >= minFaceFraction
    }

    /// Whether a face CROP clears the sharpness floor. Caller passes the already-cropped face image.
    public func cropIsSharp(_ crop: CGImage) -> Bool {
        sharpness(of: crop) >= minSharpness
    }

    /// Variance-of-Laplacian focus measure for an image. Downsamples to a small grayscale buffer,
    /// applies a 3x3 Laplacian, and returns the variance of the response. Returns 0 for a flat or
    /// undecodable image (fail-low: a frame we cannot measure is treated as not-sharp-enough, so it is
    /// skipped rather than captured — no silent garbage).
    public func sharpness(of image: CGImage) -> Double {
        guard var luma = downsampledLuma(image) else { return 0 }
        let w = luma.width, h = luma.height
        guard w >= 3, h >= 3 else { return 0 }

        // 3x3 Laplacian kernel (4-neighbour). vImage works in floats so we can take the variance
        // directly without integer-overflow concerns. All pointer access stays inside the buffer
        // closures so the storage is guaranteed live for the duration of the vImage call.
        let kernel: [Float] = [0, -1, 0,
                              -1, 4, -1,
                               0, -1, 0]
        var dst = [Float](repeating: 0, count: w * h)
        let rowBytes = w * MemoryLayout<Float>.size

        let result: vImage_Error = luma.pixels.withUnsafeMutableBufferPointer { srcBuf in
            dst.withUnsafeMutableBufferPointer { dstBuf in
                var src = vImage_Buffer(data: srcBuf.baseAddress!,
                                        height: vImagePixelCount(h), width: vImagePixelCount(w),
                                        rowBytes: rowBytes)
                var dstBuffer = vImage_Buffer(data: dstBuf.baseAddress!,
                                              height: vImagePixelCount(h), width: vImagePixelCount(w),
                                              rowBytes: rowBytes)
                return kernel.withUnsafeBufferPointer { kBuf in
                    vImageConvolve_PlanarF(&src, &dstBuffer, nil, 0, 0,
                                           kBuf.baseAddress!, 3, 3, 0,
                                           vImage_Flags(kvImageEdgeExtend))
                }
            }
        }
        guard result == kvImageNoError else { return 0 }

        // Variance of the Laplacian response.
        var mean: Float = 0
        vDSP_meanv(dst, 1, &mean, vDSP_Length(dst.count))
        var negMean = -mean
        var centered = [Float](repeating: 0, count: dst.count)
        vDSP_vsadd(dst, 1, &negMean, &centered, 1, vDSP_Length(dst.count))
        var meanSquare: Float = 0
        vDSP_measqv(centered, 1, &meanSquare, vDSP_Length(centered.count))
        return Double(meanSquare)
    }

    // MARK: - Private

    /// A small planar-float grayscale rendering of `image`, downsampled so the focus measure is cheap
    /// and roughly scale-invariant. Returns nil only on a genuine rasterisation failure.
    private func downsampledLuma(_ image: CGImage) -> (pixels: [Float], width: Int, height: Int)? {
        let longEdge = max(image.width, image.height)
        guard longEdge > 0 else { return nil }
        let scale = min(1.0, Double(sharpnessSampleEdge) / Double(longEdge))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))

        // Render to an 8-bit single-channel (grayscale) context, then promote to Float for vImage.
        let gray = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w, space: gray,
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)

        var pixels = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) { pixels[i] = Float(bytes[i]) }
        return (pixels, w, h)
    }
}
