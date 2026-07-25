import CoreGraphics
import CoreImage
import Foundation
import os

#if canImport(AVFoundation)
import AVFoundation
import CoreVideo
#endif

/// On-device capture-depth payload for Mode A depth-guided DoF
/// (`docs/superpowers/specs/2026-07-09-mode-a-depth-guided-dof-design.md` / PROTOCOL §8.8).
///
/// Binary envelope sealed as `<id>.depth.enc` under the pocket item's content key. Not an embedding,
/// not a stranger biometric — sensitive capture residue: device-local, never clear on disk, never
/// synced. Depth answers "how much blur"; person-instance masks still answer "who stays sharp".
struct CaptureDepthMap: Equatable {
    enum PixelFormat: UInt32 {
        /// Float32 disparity (larger = closer). Preferred for bokeh falloff.
        case disparityFloat32 = 1
        /// Float32 depth in metres (larger = farther).
        case depthFloat32 = 2
    }

    static let magic = Data("MCD1".utf8)
    static let currentVersion: UInt32 = 1

    let width: Int
    let height: Int
    let format: PixelFormat
    /// Row-major samples, length `width * height`.
    let samples: [Float]

    /// Which DoF quality tier a successful decode enables.
    enum Tier: String, Equatable {
        case segmentation = "seg"
        case depthGuided = "depth"
    }

    // MARK: validation

    /// Fail-closed gate: dimensions positive, sample count matches, finite values, not all-zero.
    var isValid: Bool {
        guard width > 0, height > 0 else { return false }
        guard samples.count == width * height else { return false }
        var anyNonZero = false
        for s in samples {
            guard s.isFinite else { return false }
            if s != 0 { anyNonZero = true }
        }
        return anyNonZero
    }

    /// True when this map can drive depth-guided DoF for an original of `imageSize`
    /// (exact match after upright orientation — no silent rescale).
    func matchesImageSize(_ imageSize: CGSize) -> Bool {
        Int(imageSize.width) == width && Int(imageSize.height) == height
    }

    // MARK: codec

    func encode() -> Data {
        var data = Data()
        data.append(Self.magic)
        var version = Self.currentVersion.bigEndian
        var w = UInt32(width).bigEndian
        var h = UInt32(height).bigEndian
        var fmt = format.rawValue.bigEndian
        data.append(Data(bytes: &version, count: 4))
        data.append(Data(bytes: &w, count: 4))
        data.append(Data(bytes: &h, count: 4))
        data.append(Data(bytes: &fmt, count: 4))
        samples.withUnsafeBufferPointer { buf in
            data.append(Data(buffer: buf))
        }
        return data
    }

    /// Decode a sealed payload. Returns nil on any malformation (fail closed → segmentation tier).
    static func decode(_ data: Data) -> CaptureDepthMap? {
        guard data.count >= 20 else { return nil }
        guard data.prefix(4) == magic else { return nil }
        let version: UInt32 = data.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        guard version == currentVersion else { return nil }
        let w = Int(data.subdata(in: 8..<12).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
        let h = Int(data.subdata(in: 12..<16).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
        let fmtRaw = data.subdata(in: 16..<20).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        guard let format = PixelFormat(rawValue: fmtRaw), w > 0, h > 0 else { return nil }
        let count = w * h
        let expected = 20 + count * MemoryLayout<Float>.size
        guard data.count == expected else { return nil }
        var samples = [Float](repeating: 0, count: count)
        _ = samples.withUnsafeMutableBytes { dst in
            data.copyBytes(to: dst, from: 20..<expected)
        }
        let map = CaptureDepthMap(width: w, height: h, format: format, samples: samples)
        guard map.isValid else { return nil }
        return map
    }

    // MARK: sampling

    /// Median sample in a top-left pixel rect (clamped). nil if the rect is empty after clamp.
    func median(in rect: CGRect) -> Float? {
        let x0 = max(0, Int(floor(rect.minX)))
        let y0 = max(0, Int(floor(rect.minY)))
        let x1 = min(width, Int(ceil(rect.maxX)))
        let y1 = min(height, Int(ceil(rect.maxY)))
        guard x0 < x1, y0 < y1 else { return nil }
        var vals: [Float] = []
        vals.reserveCapacity((x1 - x0) * (y1 - y0))
        for y in y0..<y1 {
            let row = y * width
            for x in x0..<x1 {
                vals.append(samples[row + x])
            }
        }
        guard !vals.isEmpty else { return nil }
        vals.sort()
        return vals[vals.count / 2]
    }

    /// Convert a sample to a "farness" in 0...1 for blur falloff (0 = focal / closest kept, 1 = farthest).
    /// Disparity: smaller = farther. Depth metres: larger = farther.
    func farness(sample: Float, focal: Float, maxAbsDelta: Float) -> Float {
        guard maxAbsDelta > 1e-6 else { return 0 }
        let delta: Float
        switch format {
        case .disparityFloat32:
            delta = max(0, focal - sample)          // closer has higher disparity
        case .depthFloat32:
            delta = max(0, sample - focal)          // farther has higher depth
        }
        return min(1, delta / maxAbsDelta)
    }

    // MARK: AVDepthData → payload

    #if canImport(AVFoundation)
    /// Build an upright depth map matching `orientation` applied to the still. nil on any failure
    /// (loud log; capture continues without depth).
    static func from(depthData: AVDepthData, orientation: CGImagePropertyOrientation) -> CaptureDepthMap? {
        let converted: AVDepthData
        if depthData.depthDataType == kCVPixelFormatType_DisparityFloat32 {
            converted = depthData
        } else if depthData.depthDataType == kCVPixelFormatType_DepthFloat32 {
            converted = depthData
        } else if let d = try? depthData.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32) {
            converted = d
        } else if let d = try? depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32) {
            converted = d
        } else {
            log.error("capture depth: could not convert AVDepthData to float32 disparity/depth")
            return nil
        }
        let format: PixelFormat = converted.depthDataType == kCVPixelFormatType_DisparityFloat32
            ? .disparityFloat32 : .depthFloat32
        let buffer = converted.depthDataMap
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        guard w > 0, h > 0,
              let base = CVPixelBufferGetBaseAddress(buffer) else {
            log.error("capture depth: empty or unreadable depth CVPixelBuffer")
            return nil
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        var samples = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
            for x in 0..<w {
                samples[y * w + x] = row[x]
            }
        }
        let raw = CaptureDepthMap(width: w, height: h, format: format, samples: samples)
        guard raw.isValid else {
            log.error("capture depth: samples failed validation (non-finite or all-zero)")
            return nil
        }
        return raw.applying(orientation: orientation)
    }
    #endif

    /// Rotate/flip samples to match the upright still (same orientations CapturedFrame applies).
    func applying(orientation: CGImagePropertyOrientation) -> CaptureDepthMap {
        switch orientation {
        case .up, .upMirrored:
            return self
        case .down, .downMirrored:
            return remapped(width: width, height: height) { x, y in
                (width - 1 - x, height - 1 - y)
            }
        case .left, .leftMirrored:
            // 90° CCW: (x,y) -> (y, w-1-x) in destination of size (h, w)
            return remapped(width: height, height: width) { x, y in
                // dest (x,y) reads source (w-1-y, x) for .left
                (width - 1 - y, x)
            }
        case .right, .rightMirrored:
            return remapped(width: height, height: width) { x, y in
                (y, height - 1 - x)
            }
        @unknown default:
            return self
        }
    }

    private func remapped(width outW: Int, height outH: Int,
                          sourceOf: (Int, Int) -> (Int, Int)) -> CaptureDepthMap {
        var out = [Float](repeating: 0, count: outW * outH)
        for y in 0..<outH {
            for x in 0..<outW {
                let (sx, sy) = sourceOf(x, y)
                guard sx >= 0, sx < width, sy >= 0, sy < height else { continue }
                out[y * outW + x] = samples[sy * width + sx]
            }
        }
        return CaptureDepthMap(width: outW, height: outH, format: format, samples: out)
    }

    /// Greyscale CIImage (0...1) where brightness = blur amount for `CIMaskedVariableBlur`,
    /// keyed to the median depth of `focalRects` (kept faces). nil if focal depth cannot be read.
    func blurMaskCIImage(focalRects: [CGRect], extent: CGRect) -> CIImage? {
        guard !focalRects.isEmpty else { return nil }
        let focals = focalRects.compactMap { median(in: $0) }
        guard !focals.isEmpty else { return nil }
        let sortedFocals = focals.sorted()
        let focal = sortedFocals[sortedFocals.count / 2]
        // Max delta across the map for normalisation (robust: 95th percentile of |delta|).
        var deltas: [Float] = []
        deltas.reserveCapacity(min(samples.count, 4096))
        let strideN = max(1, samples.count / 4096)
        for i in stride(from: 0, to: samples.count, by: strideN) {
            let s = samples[i]
            switch format {
            case .disparityFloat32: deltas.append(max(0, focal - s))
            case .depthFloat32: deltas.append(max(0, s - focal))
            }
        }
        deltas.sort()
        let maxDelta = max(deltas[Int(Float(deltas.count - 1) * 0.95)], 1e-4)

        var pixels = [UInt8](repeating: 0, count: width * height)
        for i in 0..<samples.count {
            let f = farness(sample: samples[i], focal: focal, maxAbsDelta: maxDelta)
            pixels[i] = UInt8(clamping: Int((f * 255).rounded()))
        }
        let cs = CGColorSpaceCreateDeviceGray()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                               bytesPerRow: width, space: cs, bitmapInfo: CGBitmapInfo(rawValue: 0),
                               provider: provider, decode: nil, shouldInterpolate: false,
                               intent: .defaultIntent) else { return nil }
        // CoreImage is bottom-left; our samples are top-left like face rects — flip vertically.
        let ci = CIImage(cgImage: cg)
        let flipped = ci.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                                                           tx: 0, ty: CGFloat(height)))
        if width != Int(extent.width) || height != Int(extent.height) {
            // Fail closed: caller should have matched sizes; do not silently stretch.
            return nil
        }
        return flipped.cropped(to: extent)
    }

    /// Estimated local scene-blur radius (px) at `rect` for PROTOCOL §7.12 classification.
    func localBlurRadius(at rect: CGRect, focalRects: [CGRect], maxRadius: Double) -> Double? {
        guard let head = median(in: rect) else { return nil }
        let focals = focalRects.compactMap { median(in: $0) }
        guard !focals.isEmpty else { return nil }
        let sortedFocals = focals.sorted()
        let focal = sortedFocals[sortedFocals.count / 2]
        var maxDelta: Float = 0
        for s in samples {
            switch format {
            case .disparityFloat32: maxDelta = max(maxDelta, max(0, focal - s))
            case .depthFloat32: maxDelta = max(maxDelta, max(0, s - focal))
            }
        }
        let f = farness(sample: head, focal: focal, maxAbsDelta: max(maxDelta, 1e-4))
        return Double(f) * maxRadius
    }

    private static let log = Logger(subsystem: "camera.myclick", category: "CaptureDepthMap")
}
