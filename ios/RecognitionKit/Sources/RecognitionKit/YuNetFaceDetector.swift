import Foundation
import CoreML
import CoreGraphics
import os

/// Failure modes of the YuNet secondary detector. All are surfaced loudly (no silent fallback); the
/// engine's secondary-detector union catches the throw with `try?` so a YuNet failure can only ever
/// contribute NOTHING (it never removes a Vision box, never un-blurs a face).
public enum YuNetFaceDetectorError: Error, CustomStringConvertible {
    case modelNotBundled
    case modelLoadFailed(String)
    case preprocessingFailed(String)
    case inferenceFailed(String)
    case outputMissing(String)

    public var description: String {
        switch self {
        case .modelNotBundled:           return "YuNet: YuNetFace model not bundled"
        case .modelLoadFailed(let m):    return "YuNet: model load failed — \(m)"
        case .preprocessingFailed(let m): return "YuNet: preprocessing failed — \(m)"
        case .inferenceFailed(let m):    return "YuNet: inference failed — \(m)"
        case .outputMissing(let m):      return "YuNet: expected output missing — \(m)"
        }
    }
}

/// Secondary face detector backed by YuNet (OpenCV Zoo, MIT) running as a bundled CoreML model on the
/// Neural Engine. It fills Apple Vision's profile / small-face recall gap (issue #130): Vision does not
/// fire on yaw-turned faces, so they are never obscured (a fail-open privacy miss). YuNet handles
/// non-frontal faces far better; its boxes are UNIONED with Vision's in `RecognitionEngine.recognizeStill`
/// (the thorough still path only — NOT the realtime viewfinder) and de-duplicated by the existing NMS.
///
/// On-device only: no cloud inference, no third-party runtime SDK — just CoreML + CoreGraphics, exactly
/// like `MobileFaceNetEmbedder`. Adds boxes only; it creates NO biometric. (The engine computes an
/// embedding for each detected face in memory and zeroes it after the keep/hide decision; a YuNet box is
/// just another face to embed-and-decide, never persisted.)
///
/// The detector is a cheap value; the heavy CoreML model is a lazily-loaded shared singleton
/// (`YuNetModel.shared`), so composing a fresh `YuNetFaceDetector` per capture does NOT reload the model.
/// Conforms to `FaceDetecting`: returns `[]` for a genuine no-face image, throws only on a real failure.
///
/// UNVERIFIED — must be confirmed on a Mac/device (this was authored where CoreML cannot run; see the
/// vendor README's assumption list): the input channel order + value range (currently BGR, raw 0-255,
/// no normalisation — OpenCV's `FaceDetectorYN` convention), the eye left/right mapping, the row-major
/// anchor order, and the score threshold. If recall is poor or the wrong faces blur, those knobs are
/// where to look — all live in plain Swift here / in `YuNetDecoder`, none require re-converting the model.
public struct YuNetFaceDetector: FaceDetecting {
    /// OpenCV's `FaceDetectorYN` default confidence is 0.9; we default LOWER to favour recall (the point
    /// of #130 — a missed face is a privacy fail-open, and an extra box only ever adds blur, which is
    /// safe/fail-closed and reviewable). Tunable per call site without touching the model.
    public static let defaultConfidenceThreshold: Double = 0.6

    private let confidenceThreshold: Double

    public init(confidenceThreshold: Double = YuNetFaceDetector.defaultConfidenceThreshold) {
        // DEBUG-ONLY (cutoff tuning, #131): MYCLICK_YUNET_CONF, if set to a parseable Double, overrides
        // the threshold so a debug run can lower it (e.g. 0.30) to expose the 0.5..0.7 candidate band.
        // Default behaviour (env unset) is UNCHANGED — production/normal runs are byte-identical.
        if let raw = ProcessInfo.processInfo.environment["MYCLICK_YUNET_CONF"],
           let override = Double(raw) {
            self.confidenceThreshold = override
        } else {
            self.confidenceThreshold = confidenceThreshold
        }
    }

    public func detectFaces(in image: CGImage) throws -> [FaceBox] {
        try YuNetModel.shared.detectFaces(in: image, confidenceThreshold: confidenceThreshold)
    }
}

/// Owns the single shared YuNet CoreML model. Mirrors `MobileFaceNetEmbedder`'s loading discipline:
/// lazy load under a serial queue, retry on a transient load failure (leave `model == nil` and throw so
/// the next call retries), and run inference serialised on the same queue. Compiled out of nothing — it
/// uses only CoreML, so it builds and runs identically on iOS and on the Mac bench.
final class YuNetModel {
    static let shared = YuNetModel()

    /// Resource base name. SwiftPM compiles `Resources/YuNetFace.mlpackage` to `YuNetFace.mlmodelc` and
    /// the loader prefers that; the raw-package / on-the-fly-compile fallbacks mirror the embedder.
    static let resourceName = "YuNetFace"
    /// The fixed square input edge `face_detection_yunet_2023mar.onnx` was exported with.
    static let inputEdge = 640

    private let lock = DispatchQueue(label: "camera.myclick.recognitionkit.yunet")
    private var model: MLModel?
    private var inputFeatureName: String?
    /// Log a model-load failure exactly once (no log spam every capture). A missing/broken model must be
    /// VISIBLE — the union is fail-soft, so without this the absence would be a silent no-op.
    private var didLogLoadFailure = false

    private init() {}

    func detectFaces(in image: CGImage, confidenceThreshold: Double) throws -> [FaceBox] {
        try loadIfNeeded()
        guard let model = model, let inputName = inputFeatureName else {
            throw YuNetFaceDetectorError.modelLoadFailed("model handle nil after load")
        }

        let (input, scaleX, scaleY) = try preprocess(image, expectedInputDataType: inputDataType(of: model, name: inputName))

        let provider: MLDictionaryFeatureProvider
        do {
            provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: input)])
        } catch {
            throw YuNetFaceDetectorError.inferenceFailed("MLDictionaryFeatureProvider: \(error.localizedDescription)")
        }

        // Run inference serialised on the model's queue. A nil/timed-out result throws (never traps) so
        // the engine's fail-soft `try?` simply drops this pass.
        var outputs: MLFeatureProvider?
        var inferenceError: Error?
        lock.sync {
            do { outputs = try model.prediction(from: provider) }
            catch { inferenceError = error }
        }
        if let e = inferenceError { throw YuNetFaceDetectorError.inferenceFailed(e.localizedDescription) }
        guard let outputs = outputs else {
            throw YuNetFaceDetectorError.inferenceFailed("model.prediction returned no output")
        }

        return try decodeAllStrides(from: outputs, scaleX: scaleX, scaleY: scaleY,
                                    confidenceThreshold: confidenceThreshold)
    }

    // MARK: - Decode

    /// Pull the 12 named raw heads (`cls_8`...`kps_32`), convert each to `[Float]`, and run the pure
    /// `YuNetDecoder` per stride. Strider grids assume the fixed square input (gridCols == gridRows ==
    /// inputEdge/stride). A missing output throws (the model is the wrong shape) rather than silently
    /// dropping a stride.
    private func decodeAllStrides(from outputs: MLFeatureProvider,
                                  scaleX: CGFloat, scaleY: CGFloat,
                                  confidenceThreshold: Double) throws -> [FaceBox] {
        var boxes: [FaceBox] = []
        for stride in YuNetDecoder.strides {
            let grid = Self.inputEdge / stride
            let cls = try floats(outputs, "cls_\(stride)")
            let obj = try floats(outputs, "obj_\(stride)")
            let bbox = try floats(outputs, "bbox_\(stride)")
            let kps = try floats(outputs, "kps_\(stride)")
            boxes.append(contentsOf: YuNetDecoder.decode(stride: stride,
                                                         gridCols: grid, gridRows: grid,
                                                         cls: cls, obj: obj, bbox: bbox, kps: kps,
                                                         scaleX: scaleX, scaleY: scaleY,
                                                         padX: 0, padY: 0,
                                                         confidenceThreshold: confidenceThreshold))
        }
        return boxes
    }

    /// Read a named output `MLMultiArray` into a flat `[Float]` in ROW-MAJOR (C) logical order — i.e.
    /// the (anchor, channel) order `YuNetDecoder` indexes (`cls[i]`, `bbox[i*4+j]`, `kps[i*10+j]`).
    ///
    /// CRITICAL: CoreML does NOT guarantee C-contiguous output buffers. On this model the heads come
    /// back with a PADDED inner stride — e.g. an `[1, 6400, 1]` head reports strides `[204800, 32, 1]`,
    /// so the 6400 real anchors live at physical offsets 0, 32, 64, ... (32-wide ANE alignment), NOT
    /// 0, 1, 2, ... Reading the backing buffer linearly (the old bug) gathered mostly padding from the
    /// image's first ~200 anchors, which is why the objectness head read as all-zeros and YuNet detected
    /// nothing. We therefore walk the DECLARED strides; a genuinely-contiguous array (strides == the
    /// row-major logical strides) is just the special case where this reduces to a linear read.
    private func floats(_ outputs: MLFeatureProvider, _ name: String) throws -> [Float] {
        guard let value = outputs.featureValue(for: name), let arr = value.multiArrayValue else {
            throw YuNetFaceDetectorError.outputMissing(name)
        }
        let shape = arr.shape.map { $0.intValue }
        let strides = arr.strides.map { $0.intValue }
        let rank = shape.count
        let count = shape.reduce(1, *)
        var result = [Float](repeating: 0, count: count)
        guard count > 0, rank == strides.count else { return result }

        // Typed physical reader honouring dtype. The converted model uses FP16 IO, so the FP16 branch is
        // the live one; FP32/Double are handled too.
        let readAt: (Int) -> Float
        switch arr.dataType {
        case .float16:
            let p = arr.dataPointer.assumingMemoryBound(to: Float16.self); readAt = { Float(p[$0]) }
        case .float32:
            let p = arr.dataPointer.assumingMemoryBound(to: Float.self); readAt = { p[$0] }
        case .double:
            let p = arr.dataPointer.assumingMemoryBound(to: Double.self); readAt = { Float(p[$0]) }
        default:
            // Integer or future dtype: NSNumber subscript honours strides + dtype (slow safety net;
            // YuNet's heads are all float, so this is never the live path).
            var idx = [Int](repeating: 0, count: rank)
            for li in 0..<count {
                result[li] = arr[idx.map { NSNumber(value: $0) }].floatValue
                var d = rank - 1
                while d >= 0 { idx[d] += 1; if idx[d] < shape[d] { break }; idx[d] = 0; d -= 1 }
            }
            return result
        }

        // Walk logical row-major indices, gathering each via the physical strides.
        var idx = [Int](repeating: 0, count: rank)
        for li in 0..<count {
            var off = 0
            for d in 0..<rank { off += idx[d] * strides[d] }
            result[li] = readAt(off)
            var d = rank - 1
            while d >= 0 { idx[d] += 1; if idx[d] < shape[d] { break }; idx[d] = 0; d -= 1 }
        }
        return result
    }

    // MARK: - Preprocessing

    private func inputDataType(of model: MLModel, name: String) -> MLMultiArrayDataType {
        model.modelDescription.inputDescriptionsByName[name]?.multiArrayConstraint?.dataType ?? .float32
    }

    /// Resize `image` into the model's square input by STRETCH (independent x/y scale, no padding) and
    /// pack it into an `[1, 3, inputEdge, inputEdge]` NCHW `MLMultiArray`. Returns the per-axis scales the
    /// decoder needs to map detections back to original pixel space.
    ///
    /// This mirrors `MobileFaceNetEmbedder`'s PROVEN preprocessing exactly — a full-canvas
    /// `CGContext.draw` with NO vertical flip, then reading memory row `y` as image row `y` (top-left
    /// origin) — so the same upright-pixel convention the decoder assumes holds, with no new orientation
    /// risk. The STRETCH (vs letterbox) also matches OpenCV's `FaceDetectorYN` reference, which resizes
    /// the frame straight to the input size.
    ///
    /// Channel order is BGR and values are raw 0...255 with NO mean subtraction / normalisation — the
    /// OpenCV `blobFromImage` default the model was trained/served with (assumption A1; flip to RGB or add
    /// normalisation HERE if the bench shows poor recall — no model re-conversion needed).
    private func preprocess(_ image: CGImage,
                            expectedInputDataType: MLMultiArrayDataType) throws -> (MLMultiArray, CGFloat, CGFloat) {
        let edge = Self.inputEdge
        let origW = image.width, origH = image.height
        guard origW > 0, origH > 0 else {
            throw YuNetFaceDetectorError.preprocessingFailed("zero-sized image")
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrderDefault.rawValue
        guard let ctx = CGContext(data: nil, width: edge, height: edge,
                                  bitsPerComponent: 8, bytesPerRow: edge * 4,
                                  space: colorSpace, bitmapInfo: bitmapInfo) else {
            throw YuNetFaceDetectorError.preprocessingFailed("CGContext allocation failed")
        }
        ctx.interpolationQuality = .high
        // Full-canvas stretch draw (matches the embedder's convention; no flip). The image fills the
        // whole 640x640, so detections map back with per-axis scale and zero pad.
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: edge, height: edge))

        guard let dataPtr = ctx.data else {
            throw YuNetFaceDetectorError.preprocessingFailed("CGContext.data nil")
        }
        let pixels = dataPtr.assumingMemoryBound(to: UInt8.self)

        // Build the planar NCHW BGR buffer in Float first, then copy into the MLMultiArray honouring its
        // dtype (the converted model uses FP16 IO).
        let channelStride = edge * edge
        var planar = [Float](repeating: 0, count: 3 * channelStride)
        for y in 0..<edge {
            let srcRow = y * edge * 4
            let dstRow = y * edge
            for x in 0..<edge {
                let p = srcRow + x * 4
                let r = Float(pixels[p + 0])
                let g = Float(pixels[p + 1])
                let b = Float(pixels[p + 2])
                // BGR channel order, raw 0...255 (assumption A1).
                planar[0 * channelStride + dstRow + x] = b
                planar[1 * channelStride + dstRow + x] = g
                planar[2 * channelStride + dstRow + x] = r
            }
        }

        let multiArray: MLMultiArray
        do {
            multiArray = try MLMultiArray(shape: [1, 3, NSNumber(value: edge), NSNumber(value: edge)],
                                          dataType: expectedInputDataType == .float16 ? .float16 : .float32)
        } catch {
            throw YuNetFaceDetectorError.preprocessingFailed("MLMultiArray init: \(error.localizedDescription)")
        }
        switch multiArray.dataType {
        case .float16:
            let dst = multiArray.dataPointer.assumingMemoryBound(to: Float16.self)
            for i in 0..<planar.count { dst[i] = Float16(planar[i]) }
        default:
            let dst = multiArray.dataPointer.assumingMemoryBound(to: Float.self)
            for i in 0..<planar.count { dst[i] = planar[i] }
        }

        let scaleX = CGFloat(edge) / CGFloat(origW)
        let scaleY = CGFloat(edge) / CGFloat(origH)
        return (multiArray, scaleX, scaleY)
    }

    // MARK: - Loading

    private func loadIfNeeded() throws {
        var loadError: Error?
        var shouldLog = false
        lock.sync {
            guard model == nil else { return }
            do { try loadLocked() }
            catch {
                loadError = error
                // Touch the once-only flag under the lock so it can't race; the actual os_log runs
                // outside the lock below.
                if !didLogLoadFailure { didLogLoadFailure = true; shouldLog = true }
            }
        }
        if let e = loadError {
            // Log once, loudly: a fail-soft union would otherwise hide a missing/broken model entirely.
            if shouldLog {
                os_log("YuNet secondary detector unavailable: %{public}@", log: .default, type: .error,
                       String(describing: e))
            }
            throw e
        }
    }

    /// Caller MUST hold `lock`. Loads YuNet via `Bundle.module`: precompiled `.mlmodelc` first, then a
    /// raw `.mlpackage` / `.mlmodel` compiled on the fly. `modelNotBundled` if none is present (the
    /// expected state until the converted model is added to `Package.swift` resources — see the vendor
    /// README), which fails soft at the union.
    private func loadLocked() throws {
        var modelURL: URL?
        if let compiled = Bundle.module.url(forResource: Self.resourceName, withExtension: "mlmodelc") {
            modelURL = compiled
        } else if let pkg = Bundle.module.url(forResource: Self.resourceName, withExtension: "mlpackage")
                    ?? Bundle.module.url(forResource: Self.resourceName, withExtension: "mlmodel") {
            do { modelURL = try MLModel.compileModel(at: pkg) }
            catch { throw YuNetFaceDetectorError.modelLoadFailed("MLModel.compileModel failed: \(error.localizedDescription)") }
        }
        guard let url = modelURL else { throw YuNetFaceDetectorError.modelNotBundled }

        let config = MLModelConfiguration()
        config.computeUnits = .all   // Neural Engine when available

        let loaded: MLModel
        do { loaded = try MLModel(contentsOf: url, configuration: config) }
        catch { throw YuNetFaceDetectorError.modelLoadFailed(error.localizedDescription) }

        let desc = loaded.modelDescription
        guard let inputName = desc.inputDescriptionsByName.keys.first else {
            throw YuNetFaceDetectorError.modelLoadFailed("model has no inputs")
        }
        self.model = loaded
        self.inputFeatureName = inputName
    }
}
