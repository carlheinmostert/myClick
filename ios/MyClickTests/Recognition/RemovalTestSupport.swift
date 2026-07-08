import CoreVideo
import CoreGraphics
import Foundation
@testable import MyClick

/// Small `CVPixelBuffer` builders for the removal-pipeline unit tests (inpainter, entanglement, remover).
/// No Vision, no model — just byte-poked buffers so the geometry + gate logic are testable deterministically.
enum TestBuffers {
    /// A 32BGRA buffer of `side`x`side`, every pixel `fill` (B=G=R=fill, A=255), except an optional `hole`
    /// rectangle painted `holeFill` — so a test can make a two-tone image whose keep-region mean differs from
    /// the hole pixels (proving a stub actually WRITES into the hole).
    static func bgra(side: Int, fill: UInt8, hole: CGRect? = nil, holeFill: UInt8 = 0) -> CVPixelBuffer? {
        guard let pb = make(side: side, format: kCVPixelFormatType_32BGRA) else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<side {
            let row = p + y * stride
            for x in 0..<side {
                let inHole = hole?.contains(CGPoint(x: x, y: y)) ?? false
                let v = inHole ? holeFill : fill
                let px = row + x * 4
                px[0] = v; px[1] = v; px[2] = v; px[3] = 255
            }
        }
        return pb
    }

    /// A OneComponent8 grayscale mask of `side`x`side`: white (255) inside `holeRect`, black (0) elsewhere.
    static func gray(side: Int, holeRect: CGRect) -> CVPixelBuffer? {
        guard let pb = make(side: side, format: kCVPixelFormatType_OneComponent8) else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<side {
            let row = p + y * stride
            for x in 0..<side {
                row[x] = holeRect.contains(CGPoint(x: x, y: y)) ? 255 : 0
            }
        }
        return pb
    }

    /// Read one channel byte (0=B,1=G,2=R,3=A) at (x,y) of a 32BGRA buffer.
    static func bgraByte(_ pb: CVPixelBuffer, x: Int, y: Int, channel: Int) -> UInt8 {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return 0 }
        let stride = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        return (p + y * stride + x * 4)[channel]
    }

    private static func make(side: Int, format: OSType) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, side, side, format, attrs as CFDictionary, &pb)
        return pb
    }

    /// A plain grey full CGImage for remover tests that need a `from:` image (the fakes ignore its pixels).
    static func cgImage(side: Int, grey: CGFloat = 0.5) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: grey, green: grey, blue: grey, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }
}
