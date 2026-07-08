import CoreVideo
import CoreImage
import Foundation

/// On-device inpainting seam for the person-REMOVAL option (Obscure Styles design spec section 4.2). One
/// 512x512 predict: fill the WHITE-mask hole in `image` and keep the black-mask pixels. Returns nil on ANY
/// failure (fail-closed — the caller REFUSES removal and keeps the current obscure style; never a leak, never
/// a silently bad fill). The protocol lets tests and the no-model build inject `StubInpainter`; the real
/// `LaMaInpainter` wraps the Core ML Big-LaMa model (the model binary is device-gated — see LaMaInpainter).
///
/// Mask convention (shared with the Stage-0 bench, `InpaintStage.swift`): at the Core ML boundary
/// **white = the hole to inpaint, black = keep**. A person-removal mask is a white blob over the person.
protocol Inpainting {
    /// - `image`: 512x512 32BGRA, fed 0-255.
    /// - `mask`: 512x512 OneComponent8, white (any nonzero) = hole to fill, black = keep.
    /// - Returns: a 512x512 32BGRA filled buffer, or nil on any failure.
    func inpaint(image: CVPixelBuffer, mask: CVPixelBuffer) -> CVPixelBuffer?
}

/// Deterministic, model-free inpainter: fills the hole with the mean colour of the KEPT (black-mask) region.
/// NOT a plausible fill — it exists so the whole removal pipeline (masker, entanglement gate, session router,
/// tool-mode UI, provenance) is fully testable and buildable with NO 196 MB model in CI, and so the honest-
/// partial ships and behaves. Production removal uses `LaMaInpainter`; this is the seam's unit-test double and
/// the explicit no-model placeholder. Fail-closed like the real one: any allocation failure returns nil.
struct StubInpainter: Inpainting {
    func inpaint(image: CVPixelBuffer, mask: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(image)
        let h = CVPixelBufferGetHeight(image)
        guard w > 0, h > 0,
              CVPixelBufferGetWidth(mask) == w, CVPixelBufferGetHeight(mask) == h else { return nil }

        var out: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &out) == kCVReturnSuccess,
              let dst = out else { return nil }

        CVPixelBufferLockBaseAddress(image, .readOnly)
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(image, .readOnly)
            CVPixelBufferUnlockBaseAddress(mask, .readOnly)
            CVPixelBufferUnlockBaseAddress(dst, [])
        }
        guard let srcBase = CVPixelBufferGetBaseAddress(image),
              let maskBase = CVPixelBufferGetBaseAddress(mask),
              let dstBase = CVPixelBufferGetBaseAddress(dst) else { return nil }

        let srcStride = CVPixelBufferGetBytesPerRow(image)
        let maskStride = CVPixelBufferGetBytesPerRow(mask)
        let dstStride = CVPixelBufferGetBytesPerRow(dst)
        let src = srcBase.assumingMemoryBound(to: UInt8.self)
        let msk = maskBase.assumingMemoryBound(to: UInt8.self)
        let dstp = dstBase.assumingMemoryBound(to: UInt8.self)

        // Mean of the KEPT (black-mask) BGRA pixels — the stub's "fill" colour.
        var sumB = 0, sumG = 0, sumR = 0, keptCount = 0
        for y in 0..<h {
            let srow = src + y * srcStride
            let mrow = msk + y * maskStride
            for x in 0..<w where mrow[x] == 0 {
                let p = srow + x * 4
                sumB += Int(p[0]); sumG += Int(p[1]); sumR += Int(p[2])
                keptCount += 1
            }
        }
        let meanB = keptCount > 0 ? UInt8(sumB / keptCount) : 0
        let meanG = keptCount > 0 ? UInt8(sumG / keptCount) : 0
        let meanR = keptCount > 0 ? UInt8(sumR / keptCount) : 0

        for y in 0..<h {
            let srow = src + y * srcStride
            let mrow = msk + y * maskStride
            let drow = dstp + y * dstStride
            for x in 0..<w {
                let sp = srow + x * 4
                let dp = drow + x * 4
                if mrow[x] == 0 {
                    dp[0] = sp[0]; dp[1] = sp[1]; dp[2] = sp[2]; dp[3] = sp[3]   // keep byte-for-byte
                } else {
                    dp[0] = meanB; dp[1] = meanG; dp[2] = meanR; dp[3] = 255     // fill the hole
                }
            }
        }
        return dst
    }
}
