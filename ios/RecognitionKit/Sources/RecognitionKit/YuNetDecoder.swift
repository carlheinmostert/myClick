import CoreGraphics
import Foundation

/// Pure decode of YuNet's raw multi-stride head tensors into `FaceBox`es. This is the load-bearing,
/// custom part of the YuNet integration and is deliberately SEPARATE from `YuNetFaceDetector` (which
/// owns CoreML) so it can be unit-tested WITHOUT a CoreML runtime, on any platform — the conversion was
/// done in a Linux cloud session where the model could not be run, so every line of this decode is
/// reviewed and tested as math, not validated against a live model. See the YuNet vendor README for the
/// full provenance + the unverified assumptions Carl must confirm on a Mac.
///
/// YuNet (`face_detection_yunet_2023mar.onnx`, OpenCV Zoo, MIT) is an anchor-free detector with three
/// output strides (8, 16, 32). For a fixed 640x640 input the feature grids are 80x80, 40x40, 20x20.
/// For each stride the model emits four flat tensors (this is what the converted `.mlpackage` returns,
/// addressed by the names this decoder expects — `cls_8`, `obj_8`, `bbox_8`, `kps_8`, ...):
///   - `cls`  [gridRows*gridCols, 1]  — per-anchor face classification score, ALREADY sigmoid-activated
///                                       (the ONNX graph applies the sigmoid), so it is in 0...1.
///   - `obj`  [gridRows*gridCols, 1]  — per-anchor objectness/IoU score, also sigmoid-activated (0...1).
///   - `bbox` [gridRows*gridCols, 4]  — per-anchor box regression (dx, dy, dw, dh).
///   - `kps`  [gridRows*gridCols, 10] — per-anchor 5 landmark (x, y) regressions.
///
/// The per-anchor confidence is the geometric mean `sqrt(cls * obj)` (OpenCV's `FaceDetectorYN` rule).
///
/// ANCHOR ORDER (assumption A3 in the README): a stride's anchors are flattened ROW-MAJOR over the
/// feature grid, so flat index `i` maps to grid cell `(row: i / gridCols, col: i % gridCols)`. This is
/// the order an `NCHW -> [N, H*W, C]` reshape produces and the order OpenCV's prior generation uses.
///
/// BOX DECODE (OpenCV `FaceDetectorYN::postProcess`): for grid cell (row r, col c) at stride s
///   cx = (c + bbox.dx) * s,  cy = (r + bbox.dy) * s,  w = exp(bbox.dw) * s,  h = exp(bbox.dh) * s
/// giving a top-left-origin box `(cx - w/2, cy - h/2, w, h)` in the model-input pixel space (the square
/// the image was resized into). Landmarks decode the same way (no exp): `lx = (c + kps.x) * s`,
/// `ly = (r + kps.y) * s`.
///
/// All coordinates are then mapped from model-input space back to ORIGINAL image pixel space through
/// the resize transform the detector used: `model = orig*scale + pad` per axis, so the inverse is
/// `orig = (model - pad)/scale`. (The detector resizes by STRETCH — independent `scaleX`/`scaleY`, zero
/// pad — matching OpenCV's reference; a letterbox detector would instead pass a uniform scale + pad.)
/// The returned `FaceBox.rect`/eyes are therefore in the SAME convention as `FaceDetector.boxes(...)`:
/// pixel coordinates, top-left origin, in the upright image.
public enum YuNetDecoder {
    /// The three output strides of `face_detection_yunet_2023mar.onnx`.
    public static let strides: [Int] = [8, 16, 32]
    /// YuNet emits five facial landmarks per anchor.
    public static let landmarkCount: Int = 5

    /// DEBUG-ONLY (cutoff tuning, #131): true when `MYCLICK_YUNET_DEBUG=1`. Gates the per-candidate
    /// stderr confidence log in `decode(...)`. Read once per call site; default (env unset) is false so
    /// normal/production runs are byte-identical.
    static var debugLoggingEnabled: Bool {
        ProcessInfo.processInfo.environment["MYCLICK_YUNET_DEBUG"] == "1"
    }

    /// Decode ONE stride's raw head tensors into `FaceBox`es in ORIGINAL image pixel space.
    ///
    /// - Parameters:
    ///   - stride: the output stride (8, 16, or 32).
    ///   - gridCols / gridRows: the feature-grid dimensions for this stride (inputSize/stride for a
    ///     square input). Passed explicitly (not derived) so tests can drive a tiny synthetic grid.
    ///   - cls / obj: per-anchor scores, length `gridRows*gridCols`, each value in 0...1.
    ///   - bbox: per-anchor (dx,dy,dw,dh), length `gridRows*gridCols*4`.
    ///   - kps: per-anchor 5 (x,y) landmark regressions, length `gridRows*gridCols*10`.
    ///   - scaleX / scaleY / padX / padY: the resize transform that mapped the original image into the
    ///     model input (`model = orig*scale + pad`). For the detector's stretch resize pass
    ///     `scaleX: inputW/origW, scaleY: inputH/origH, padX: 0, padY: 0`; for an identity (already
    ///     model-sized) image pass `scaleX: 1, scaleY: 1, padX: 0, padY: 0`.
    ///   - confidenceThreshold: anchors scoring below this are dropped. The engine's `BoxMerging` NMS
    ///     dedupes whatever survives, so this is purely a recall/precision (and latency) knob.
    /// - Returns: `FaceBox`es with `rect` and eye landmarks populated; pose (yaw/pitch/roll) and smile
    ///   are nil (YuNet does not emit them). Eyes follow the project convention `leftEye` == image-left.
    public static func decode(stride: Int,
                              gridCols: Int,
                              gridRows: Int,
                              cls: [Float],
                              obj: [Float],
                              bbox: [Float],
                              kps: [Float],
                              scaleX: CGFloat,
                              scaleY: CGFloat,
                              padX: CGFloat,
                              padY: CGFloat,
                              confidenceThreshold: Double) -> [FaceBox] {
        let anchors = gridRows * gridCols
        // Defensive length checks: a malformed tensor must not trap. A short tensor yields no boxes
        // (the secondary union is additive, so contributing nothing is the safe degrade).
        guard anchors > 0,
              cls.count >= anchors, obj.count >= anchors,
              bbox.count >= anchors * 4, kps.count >= anchors * (landmarkCount * 2),
              scaleX > 0, scaleY > 0 else { return [] }

        let s = CGFloat(stride)
        var out: [FaceBox] = []
        out.reserveCapacity(8)

        // DEBUG-ONLY (cutoff tuning, issue #131): when MYCLICK_YUNET_DEBUG=1, log EVERY decoded
        // candidate's confidence + box BEFORE the threshold filter, so the full 0..1 distribution is
        // greppable on stderr. No effect on output; pure observation. Production runs (env unset) skip it.
        let debugLog = YuNetDecoder.debugLoggingEnabled

        for i in 0..<anchors {
            let score = Double((cls[i] * obj[i]).squareRootClampedToZero())

            let r = CGFloat(i / gridCols)
            let c = CGFloat(i % gridCols)

            // Box in model-input pixel space (top-left origin).
            let b = i * 4
            let cx = (c + CGFloat(bbox[b + 0])) * s
            let cy = (r + CGFloat(bbox[b + 1])) * s
            let w = CGFloat(exp(Double(bbox[b + 2]))) * s
            let h = CGFloat(exp(Double(bbox[b + 3]))) * s
            // exp() can overflow on a wild regression value; drop non-finite / non-positive boxes
            // rather than emit a NaN/inf rect that would poison downstream geometry.
            guard w.isFinite, h.isFinite, w > 0, h > 0 else { continue }

            // Map model-space -> original image space (inverse resize).
            let rect = mapRect(CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h),
                               scaleX: scaleX, scaleY: scaleY, padX: padX, padY: padY)

            let passed = score >= confidenceThreshold
            if debugLog {
                // Reconstruct the upright-image dimensions from the resize transform (origDim = inputDim/scale)
                // to report normalized coords too. inputDim = stride * grid for this stride; equivalently the
                // image edge that scale maps from. We derive each axis independently.
                let origW = scaleX > 0 ? CGFloat(s) * CGFloat(gridCols) / scaleX : 0
                let origH = scaleY > 0 ? CGFloat(s) * CGFloat(gridRows) / scaleY : 0
                let nx = origW > 0 ? rect.minX / origW : 0
                let ny = origH > 0 ? rect.minY / origH : 0
                let nw = origW > 0 ? rect.width / origW : 0
                let nh = origH > 0 ? rect.height / origH : 0
                FileHandle.standardError.write(Data(
                    ("[YuNetDebug] conf=\(String(format: "%.3f", score))" +
                     " box=[\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))]" +
                     " norm=[\(String(format: "%.3f", Double(nx))),\(String(format: "%.3f", Double(ny)))," +
                     "\(String(format: "%.3f", Double(nw))),\(String(format: "%.3f", Double(nh)))]" +
                     " stride=\(stride) passed=\(passed)\n").utf8))
            }

            guard passed else { continue }

            // Landmarks. YuNet order: [0]=right eye, [1]=left eye, [2]=nose, [3]=right mouth corner,
            // [4]=left mouth corner. FaceBox.leftEye is the IMAGE-LEFT eye (the convention FaceAlignment's
            // canonical targets and FaceDetector/Vision use); for a frontal upright face the subject's
            // RIGHT eye sits image-left, so FaceBox.leftEye <- YuNet point 0 and rightEye <- point 1.
            // (Assumption A2 in the README — a swap would 180-rotate the aligned crop and crater the match.)
            let k = i * (landmarkCount * 2)
            let yunetRightEye = mapPoint(x: (c + CGFloat(kps[k + 0])) * s,
                                         y: (r + CGFloat(kps[k + 1])) * s,
                                         scaleX: scaleX, scaleY: scaleY, padX: padX, padY: padY)
            let yunetLeftEye = mapPoint(x: (c + CGFloat(kps[k + 2])) * s,
                                        y: (r + CGFloat(kps[k + 3])) * s,
                                        scaleX: scaleX, scaleY: scaleY, padX: padX, padY: padY)

            out.append(FaceBox(rect: rect,
                               yaw: nil, pitch: nil, roll: nil,
                               leftEye: yunetRightEye.isFinitePoint ? yunetRightEye : nil,
                               rightEye: yunetLeftEye.isFinitePoint ? yunetLeftEye : nil,
                               smile: nil))
        }
        return out
    }

    // MARK: - Resize inverse

    /// model-space point -> original image pixel space. `model = orig*scale + pad`, so `orig = (model - pad)/scale`.
    private static func mapPoint(x: CGFloat, y: CGFloat,
                                 scaleX: CGFloat, scaleY: CGFloat,
                                 padX: CGFloat, padY: CGFloat) -> CGPoint {
        CGPoint(x: (x - padX) / scaleX, y: (y - padY) / scaleY)
    }

    private static func mapRect(_ rect: CGRect,
                                scaleX: CGFloat, scaleY: CGFloat,
                                padX: CGFloat, padY: CGFloat) -> CGRect {
        CGRect(x: (rect.minX - padX) / scaleX,
               y: (rect.minY - padY) / scaleY,
               width: rect.width / scaleX,
               height: rect.height / scaleY)
    }
}

private extension Float {
    /// `sqrt`, but a negative argument (only possible from a malformed tensor) clamps to 0 rather than
    /// producing NaN — keeps the confidence comparison total.
    func squareRootClampedToZero() -> Float { self <= 0 ? 0 : self.squareRoot() }
}

private extension CGPoint {
    var isFinitePoint: Bool { x.isFinite && y.isFinite }
}
