import CoreImage
import CoreGraphics
import CoreVideo
import Foundation
import os

/// The outcome of a removal attempt (Obscure Styles design spec section 4.2). Removal only ever REMOVES or
/// REFUSES — it can never reveal, un-blur, or under-obscure anyone (fail-closed, one direction only).
enum RemovalOutcome: Equatable {
    /// The full-res upright image with the stranger erased and the background filled.
    case removed(CGImage)
    /// A plain-English reason the stranger was NOT removed; the caller keeps the current obscure style.
    case refused(reason: String)
}

/// Erases ONE tapped stranger from a photo, or honestly refuses (Obscure Styles design spec section 4.2). The
/// protocol lets `LightTableSession` inject a fake/spy in tests; production is `PersonRemover`.
protocol PersonRemoving {
    /// - `targetFaceRect`: the tapped stranger's face box, full-res pixels, TOP-LEFT origin (`FaceRecord.rect`).
    /// - `keptFaceRects`: the recognised subjects to protect (same convention).
    /// - `image`: the full-res upright base to erase from.
    func remove(targetFaceRect: CGRect, keptFaceRects: [CGRect], from image: CGImage) -> RemovalOutcome

    /// BRUSH-TRACED removal (person-removal v2, spec section 4.2). Erases a PRE-TRACED target region — the
    /// whole-body mask a brush stroke produced (snapped to the ROI-scoped person silhouette, or the smoothed
    /// brushed region when segmentation wasn't confident) — inpainting from the clean base. `targetMask` is
    /// white over the pixels to erase; `keptUnionMask` is white over the recognised bodies to protect (nil when
    /// nobody is nearby). Both are full-resolution CIImages on a black full-extent canvas (bottom-left origin).
    /// Uses the STRICTER entanglement threshold. A default fail-closed refusal is provided so a fake that only
    /// exercises the face-box path never erases by accident.
    func remove(targetMask: CIImage, keptUnionMask: CIImage?, from image: CGImage) -> RemovalOutcome
}

extension PersonRemoving {
    func remove(targetMask: CIImage, keptUnionMask: CIImage?, from image: CGImage) -> RemovalOutcome {
        .refused(reason: "Removal isn't available right now.")
    }
}

/// Erases ONE tapped stranger from a photo (design spec section 4.2), or honestly refuses. Orchestrates:
///   1. instance masks (`PersonRemovalMasking`) — the target instance + the kept-subjects union,
///   2. the entanglement gate (`RemovalEntanglement`) — refuse when the dilated removal mask overlaps a kept
///      subject beyond the threshold ("too close to someone you're keeping"),
///   3. the 512 crop + binarise + dilate (ported from the Stage-0 bench `InpaintStage`),
///   4. the inpaint pass (`Inpainting` — LaMa in production, Stub/absent -> refuse), and
///   5. the feathered hole composite back into the full-res image.
/// Never throws; every failure mode returns `.refused` with an honest reason.
struct PersonRemover: PersonRemoving {
    private let masker: any PersonRemovalMasking
    private let inpainter: any Inpainting
    /// Removal-mask dilation radius AT THE 512 model scale — grows the hole past the silhouette so the fill
    /// has clean context and no rim of the removed person survives. The bench's default.
    private let dilatePx: Double
    private static let modelSide = 512
    private static let log = Logger(subsystem: "camera.myclick", category: "PersonRemover")

    /// Production default: the real LaMa if its (device-gated) model is bundled, else the deterministic stub —
    /// which, being not-plausible, makes removal visibly a placeholder rather than shipping a bad fill silently.
    /// In production, when neither a bundled model NOR a meaningful fill is available, the honest path is that
    /// `LaMaInpainter()` is nil and this falls to the stub; a caller wanting strict "model-or-refuse" injects
    /// `inpainter: LaMaInpainter() ?? NoInpainter()`.
    init(masker: any PersonRemovalMasking = PersonRemovalMasker(),
         inpainter: any Inpainting = LaMaInpainter() ?? StubInpainter(),
         dilatePx: Double = 12) {
        self.masker = masker
        self.inpainter = inpainter
        self.dilatePx = dilatePx
    }

    func remove(targetFaceRect: CGRect, keptFaceRects: [CGRect], from image: CGImage) -> RemovalOutcome {
        guard let masks = masker.masks(in: image, targetFaceRect: targetFaceRect,
                                       keptFaceRects: keptFaceRects) else {
            return .refused(reason: "Can't remove — this photo can't be processed right now.")
        }
        guard masks.targetMatched else {
            return .refused(reason: "Can't find that person to remove.")
        }
        return erase(target: masks.target, keptUnion: masks.keptUnion, from: image)
    }

    func remove(targetMask: CIImage, keptUnionMask: CIImage?, from image: CGImage) -> RemovalOutcome {
        erase(target: targetMask, keptUnion: keptUnionMask, from: image)
    }

    /// THE SHARED ERASE CORE both entries funnel through (the face-box path and the brush-traced-mask path):
    /// the 512 crop + binarise + dilate, the STRICT entanglement gate, the inpaint pass, and the feathered hole
    /// composite. Never throws; every failure mode returns `.refused` with an honest reason. Removal only ever
    /// ERASES or REFUSES — it can never reveal, un-blur, or under-obscure (fail-closed, one direction only).
    private func erase(target: CIImage, keptUnion: CIImage?, from image: CGImage) -> RemovalOutcome {
        // THE WHOLE ERASE runs inside one autoreleasepool: the CoreImage graphs, the 512 render buffers, and the
        // full-res composite all allocate transient memory that MUST be freed the instant the pass returns — the
        // fp32 LaMa model is already resident, so leaving these to a later drain is what tipped the process into
        // a jetsam kill (Carl's device bomb-out). Every failure mode still returns `.refused` (never throws).
        autoreleasepool {
            eraseCore(target: target, keptUnion: keptUnion, from: image)
        }
    }

    private func eraseCore(target: CIImage, keptUnion: CIImage?, from image: CGImage) -> RemovalOutcome {
        let masks = (target: target, keptUnion: keptUnion)
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let side = CGFloat(Self.modelSide)
        InpaintDiag.log("erase.begin img=\(image.width)x\(image.height) freeMB=\(InpaintDiag.availableMB())")

        // Working crop in CI space (bottom-left origin): the target bbox, +50% each side, squarish, clamped.
        guard let bboxCI = Self.maskBoundingBoxCI(masks.target, imageExtent: extent) else {
            InpaintDiag.log("erase.refuse reason=empty-mask")
            return .refused(reason: "Can't find that person to remove.")
        }
        let cropCI = Self.squarishExpandedRect(bboxCI, imageWidth: image.width, imageHeight: image.height)
        guard cropCI.width >= 8, cropCI.height >= 8 else {
            InpaintDiag.log("erase.refuse reason=degenerate-crop")
            return .refused(reason: "Can't remove that person cleanly.")
        }

        let toModelSpace: (CIImage) -> CIImage = { img in
            img.cropped(to: cropCI)
                .transformed(by: CGAffineTransform(translationX: -cropCI.minX, y: -cropCI.minY))
                .transformed(by: CGAffineTransform(scaleX: side / cropCI.width, y: side / cropCI.height))
                .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        }

        // Dilated + binarised target hole at 512 (white = hole), the shared LaMa mask convention.
        var targetMask512 = toModelSpace(masks.target)
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.5])
        if dilatePx > 0 {
            targetMask512 = targetMask512
                .applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": dilatePx])
                .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        }

        guard let imageBuffer = Self.makeBuffer(side: Self.modelSide, format: kCVPixelFormatType_32BGRA),
              let maskBuffer = Self.makeBuffer(side: Self.modelSide, format: kCVPixelFormatType_OneComponent8)
        else {
            InpaintDiag.log("erase.refuse reason=buffer-alloc freeMB=\(InpaintDiag.availableMB())")
            return .refused(reason: "Can't remove that person right now.")
        }

        let base = CIImage(cgImage: image)
        sharedObscurerContext.render(toModelSpace(base), to: imageBuffer,
                                     bounds: CGRect(x: 0, y: 0, width: side, height: side),
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        sharedObscurerContext.render(targetMask512, to: maskBuffer,
                                     bounds: CGRect(x: 0, y: 0, width: side, height: side),
                                     colorSpace: CGColorSpaceCreateDeviceGray())

        // ENTANGLEMENT GATE: compare the dilated removal hole against the kept union in the SAME 512 crop frame.
        if let keptUnion = masks.keptUnion,
           let keptBuffer = Self.makeBuffer(side: Self.modelSide, format: kCVPixelFormatType_OneComponent8) {
            let keptMask512 = toModelSpace(keptUnion)
                .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.5])
            sharedObscurerContext.render(keptMask512, to: keptBuffer,
                                         bounds: CGRect(x: 0, y: 0, width: side, height: side),
                                         colorSpace: CGColorSpaceCreateDeviceGray())
            if RemovalEntanglement.isEntangled(removalMask: maskBuffer, keptMask: keptBuffer,
                                               threshold: RemovalEntanglement.strictOverlapThreshold) {
                InpaintDiag.log("erase.refuse reason=entangled")
                return .refused(reason: "Can't remove cleanly — too close to someone you're keeping.")
            }
        }

        // Inpaint the 512 crop. A nil fill (no model bundled / predict failed / mem guard) is an honest refusal,
        // not a leak. The inpainter itself is fully guarded + autoreleasepool-wrapped (see LaMaInpainter).
        guard let output = inpainter.inpaint(image: imageBuffer, mask: maskBuffer) else {
            InpaintDiag.log("erase.refuse reason=inpaint-nil freeMB=\(InpaintDiag.availableMB())")
            return .refused(reason: "Removal isn't available right now.")
        }

        // Composite ONLY the hole pixels (feathered edge) from the 512 output back into the full-res image.
        guard let composited = Self.compositeFill(output512: output, cropCI: cropCI, mask512: targetMask512,
                                                  base: base, extent: extent) else {
            InpaintDiag.log("erase.refuse reason=composite-nil freeMB=\(InpaintDiag.availableMB())")
            return .refused(reason: "Can't remove that person right now.")
        }
        InpaintDiag.log("erase.ok freeMB=\(InpaintDiag.availableMB())")
        return .removed(composited)
    }

    // MARK: - Geometry (ported from InpaintStage)

    /// Bounding box of the mask's white pixels in CI space (bottom-left origin), computed on a bounded working
    /// raster so a 12-megapixel scan is avoided. nil when the mask is empty.
    private static func maskBoundingBoxCI(_ mask: CIImage, imageExtent: CGRect) -> CGRect? {
        let W = imageExtent.width, H = imageExtent.height
        let workSide: CGFloat = 512
        let scale = min(1, workSide / max(W, H))
        let workW = max(1, Int(W * scale)), workH = max(1, Int(H * scale))
        guard let buffer = makeBuffer(width: workW, height: workH, format: kCVPixelFormatType_OneComponent8)
        else { return nil }
        let scaled = mask.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        sharedObscurerContext.render(scaled, to: buffer,
                                     bounds: CGRect(x: 0, y: 0, width: workW, height: workH),
                                     colorSpace: CGColorSpaceCreateDeviceGray())

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let baseAddr = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = baseAddr.assumingMemoryBound(to: UInt8.self)
        // `CIContext.render(_:to:CVPixelBuffer:)` writes an UPRIGHT image — buffer ROW 0 = TOP — while a CIImage's
        // origin is BOTTOM-left. So a white pixel at CI-y = Y lands at buffer row (workH-1-Y): the vertical axis
        // is FLIPPED (X is preserved). We scan in buffer rows, then convert back to CI (bottom-left) below.
        var minX = workW, maxX = -1, minRow = workH, maxRow = -1
        for r in 0..<workH {
            let row = ptr + r * stride
            for x in 0..<workW where row[x] > 127 {
                if x < minX { minX = x }; if x > maxX { maxX = x }
                if r < minRow { minRow = r }; if r > maxRow { maxRow = r }
            }
        }
        guard maxX >= minX, maxRow >= minRow else { return nil }
        // Buffer rows -> CI-y (flip): the top-most white row (minRow) is the HIGHEST CI-y. Scale back up by 1/scale.
        let inv = 1 / scale
        let ciMinY = CGFloat(workH - 1 - maxRow)
        let ciHeight = CGFloat(maxRow - minRow + 1)
        return CGRect(x: CGFloat(minX) * inv, y: ciMinY * inv,
                      width: CGFloat(maxX - minX + 1) * inv, height: ciHeight * inv)
            .intersection(imageExtent)
    }

    /// Union bbox -> working crop: +50% each side, expand the shorter axis toward square, clamp to the image.
    /// The crop is built from the WHOLE-BODY instance mask's bounding box (`maskBoundingBoxCI(masks.target)`),
    /// so a tall standing body yields a tall bbox and the squarish expansion grows the WIDTH to cover it — the
    /// LaMa crop spans the whole body, never just the head (v2 change f). Internal so the whole-body-crop
    /// geometry is unit-checked without Vision.
    static func squarishExpandedRect(_ bbox: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect {
        var rect = bbox.insetBy(dx: -bbox.width * 0.5, dy: -bbox.height * 0.5)
        let s = max(rect.width, rect.height)
        rect = rect.insetBy(dx: -(s - rect.width) / 2, dy: -(s - rect.height) / 2)
        let bounds = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        return rect.integral.intersection(bounds)
    }

    /// Paste ONLY the hole pixels (small feather) from the 512 output back into the full-res upright image.
    private static func compositeFill(output512: CVPixelBuffer, cropCI: CGRect, mask512: CIImage,
                                      base: CIImage, extent: CGRect) -> CGImage? {
        let side = CGFloat(modelSide)
        let toImageSpace: (CIImage) -> CIImage = { img in
            img.transformed(by: CGAffineTransform(scaleX: cropCI.width / side, y: cropCI.height / side))
                .transformed(by: CGAffineTransform(translationX: cropCI.minX, y: cropCI.minY))
                .cropped(to: cropCI)
        }
        let fillFull = toImageSpace(CIImage(cvPixelBuffer: output512))
        let featheredMask = mask512
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 2.5])
            .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        let maskFull = toImageSpace(featheredMask)
        let blended = fillFull.composited(over: base)
            .applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: base,
                kCIInputMaskImageKey: maskFull,
            ])
        return renderObscured(blended, from: extent)
    }

    // MARK: - Buffers

    private static func makeBuffer(side: Int, format: OSType) -> CVPixelBuffer? {
        makeBuffer(width: side, height: side, format: format)
    }
    private static func makeBuffer(width: Int, height: Int, format: OSType) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attrs as CFDictionary, &pb)
        return pb
    }
}

/// A never-fills inpainter for a strict "model-or-refuse" production wiring (`LaMaInpainter() ?? NoInpainter()`)
/// and for the router's fail-closed test: `inpaint` always returns nil, so `PersonRemover` refuses.
struct NoInpainter: Inpainting {
    func inpaint(image: CVPixelBuffer, mask: CVPixelBuffer) -> CVPixelBuffer? { nil }
}
