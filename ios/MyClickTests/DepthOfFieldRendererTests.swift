import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

final class DepthOfFieldRendererTests: XCTestCase {

    // MARK: doubles

    private final class StubMasker: PersonInstanceMasking {
        var mask: CIImage?
        var calls = 0
        init(mask: CIImage?) { self.mask = mask }
        func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? {
            calls += 1
            return mask
        }
    }

    private final class RecordingObscurer: ImageObscuring {
        var receivedBoxes: [[CGRect]] = []
        var receivedImages: [CGImage] = []
        var result: CGImage?
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            receivedBoxes.append(boxes)
            receivedImages.append(image)
            return result ?? image
        }
    }

    // MARK: fixtures (in-code, per MyClickTests convention — no bundle images)

    /// 64x64 test scene: left half solid red, right half a 4-px black/white checkerboard whose
    /// high frequency makes any blur measurable.
    private func scene() -> CGImage {
        let side = 64
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
        for y in stride(from: 0, to: side, by: 4) {
            for x in stride(from: 32, to: side, by: 4) {
                let on = ((x / 4) + (y / 4)) % 2 == 0
                ctx.setFillColor(CGColor(gray: on ? 1 : 0, alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: 4, height: 4))
            }
        }
        return ctx.makeImage()!
    }

    /// 64x64 FULL-frame 4-px checkerboard — high frequency everywhere, so a blur is measurable in
    /// any region (unlike `scene()`, whose left half is flat red).
    private func checkerScene() -> CGImage {
        let side = 64
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for y in stride(from: 0, to: side, by: 4) {
            for x in stride(from: 0, to: side, by: 4) {
                let on = ((x / 4) + (y / 4)) % 2 == 0
                ctx.setFillColor(CGColor(gray: on ? 1 : 0, alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: 4, height: 4))
            }
        }
        return ctx.makeImage()!
    }

    private func solidGreen(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// RGBA of one pixel, TOP-LEFT-origin coordinates.
    private func pixel(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y),
                                   width: image.width, height: image.height))
        return data
    }

    private let keptFace = FaceRecord(rect: CGRect(x: 4, y: 4, width: 12, height: 12),
                                      isMatch: true, isHidden: false,
                                      source: "detected", shape: "rect")
    /// FAR from the kept face and small enough that the 64-px scene's 12-px scene blur clears the
    /// per-head anonymity floor (max(12*0.10, 8) = 8) — the deep-bokeh MELT case.
    private let strangerFace = FaceRecord(rect: CGRect(x: 40, y: 8, width: 12, height: 12),
                                          isMatch: false, isHidden: true,
                                          source: "detected", shape: "rect")
    /// Hard against the kept face's focal-plane band (kept x:4..16 grown by ramp 6 + 0.25*12 = 9 →
    /// x:-5..25) — the ON-THE-SHARP-PLANE obscure case.
    private let nearStrangerFace = FaceRecord(rect: CGRect(x: 18, y: 4, width: 12, height: 12),
                                              isMatch: false, isHidden: true,
                                              source: "detected", shape: "rect")
    /// White over the LEFT half — the "kept subject" region of the test scene.
    private var leftHalfMask: CIImage {
        CIImage(color: CIColor.white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
    }
    /// The left-half kept mask with a 12-px BLACK HOLE punched inside it (a seatbelt/hand across a
    /// recognised torso) — the incomplete instance mask the completion pass must fill.
    private var holedLeftMask: CIImage {
        let hole = CIImage(color: CIColor.black).cropped(to: CGRect(x: 8, y: 26, width: 12, height: 12))
        return hole.composited(over: leftHalfMask).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
    }
    /// A RAGGED mask that (wrongly) marks the WHOLE frame sharp — including the stranger's region.
    /// The completion pass's stranger knockout must still keep the stranger blurred.
    private var allSharpMask: CIImage {
        CIImage(color: CIColor.white).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
    }

    // MARK: tests

    func test_keptRegionStaysSharp_backgroundBlurs() throws {
        let img = scene()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask),
                                            obscurer: RecordingObscurer())
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace],
                                                style: .mosaic(.square), quality: .develop))
        // Sharp side: a pixel deep inside the mask is (near-)identical to the original.
        let origL = pixel(img, x: 8, y: 32), outL = pixel(out, x: 8, y: 32)
        for c in 0..<3 { XCTAssertEqual(Double(outL[c]), Double(origL[c]), accuracy: 4) }
        // Blurred side: the checkerboard's hard contrast is gone — a pixel that was pure
        // white/black is now a mid grey (well over the tolerance).
        let origR = pixel(img, x: 56, y: 32), outR = pixel(out, x: 56, y: 32)
        XCTAssertGreaterThan(abs(Double(outR[0]) - Double(origR[0])), 40)
    }

    // MARK: conditional-obscure rule (PROTOCOL.md 7.12)

    /// A stranger already dissolved into deep bokeh gets NO style patch — it melts. The obscurer is
    /// never called, and the head region is genuinely blurred (not a crisp style fill).
    func test_strangerWithDeepBlur_melts_notObscured() throws {
        let img = scene()
        let recorder = RecordingObscurer()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask),
                                            obscurer: recorder)
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace, strangerFace],
                                                style: .mosaic(.square), quality: .develop))
        // No obscure pass at all — the bokeh is the anonymisation.
        XCTAssertTrue(recorder.receivedBoxes.isEmpty)
        // The stranger's region is blurred: the checkerboard's hard contrast is gone.
        let origS = pixel(img, x: 46, y: 14), outS = pixel(out, x: 46, y: 14)
        XCTAssertGreaterThan(abs(Double(outS[0]) - Double(origS[0])), 40)
    }

    /// A stranger too close to the focal/sharp plane is STILL obscured — but blended into the bokeh:
    /// the obscurer runs on the CLEAN original BEFORE the scene blur (so the same blur carries over
    /// the fill), never crisp-composited last over the finished bokeh.
    func test_strangerOnSharpPlane_obscuredBeforeSceneBlur_blended() throws {
        let img = scene()
        let recorder = RecordingObscurer()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask),
                                            obscurer: recorder)
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace, nearStrangerFace],
                                                style: .mosaic(.square), quality: .develop))
        XCTAssertNotNil(out)
        // The obscure happened, and ONLY for the stranger (never the kept face).
        XCTAssertEqual(recorder.receivedBoxes, [[nearStrangerFace.rect]])
        // The image handed to the obscurer is the CLEAN, un-blurred original — the high-frequency
        // checkerboard survives byte-for-byte. This is the "obscure before the scene blur" arm: the
        // fill is destroyed first, then the scene blur softens it into the bokeh (blended), the
        // opposite of the retired crisp-last composite.
        let received = try XCTUnwrap(recorder.receivedImages.first)
        let origR = pixel(img, x: 56, y: 32), recR = pixel(received, x: 56, y: 32)
        for c in 0..<3 { XCTAssertEqual(Double(recR[c]), Double(origR[c]), accuracy: 4) }
    }

    /// Recognised (kept) subjects are never handed to the obscurer, whatever the stranger mix.
    func test_recognisedSubjects_neverObscured() throws {
        let recorder = RecordingObscurer()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask),
                                            obscurer: recorder)
        _ = renderer.render(original: scene(),
                            faces: [keptFace, nearStrangerFace, strangerFace],
                            style: .mosaic(.square), quality: .develop)
        for boxes in recorder.receivedBoxes {
            XCTAssertFalse(boxes.contains(keptFace.rect))
        }
    }

    // MARK: classification logic (pure — the melt/obscure floor decision, PROTOCOL.md 7.12)

    func test_classify_deepBlurFarHead_melts() {
        let head = CGRect(x: 200, y: 200, width: 100, height: 100)      // floor = 10
        let (melt, obscure) = DepthOfFieldRenderer.classifyStrangerHeads(
            [head], keptFaceRects: [CGRect(x: 0, y: 0, width: 40, height: 40)],
            sceneBlurRadius: 42, focusRampRadius: 21)                   // 42 >= 10, far away
        XCTAssertEqual(melt, [head])
        XCTAssertTrue(obscure.isEmpty)
    }

    func test_classify_weakBlurForHeadSize_obscures_failClosed() {
        let head = CGRect(x: 500, y: 500, width: 300, height: 300)      // floor = 30
        let (melt, obscure) = DepthOfFieldRenderer.classifyStrangerHeads(
            [head], keptFaceRects: [CGRect(x: 0, y: 0, width: 40, height: 40)],
            sceneBlurRadius: 20, focusRampRadius: 10)                   // 20 < 30 — too weak
        XCTAssertTrue(melt.isEmpty)
        XCTAssertEqual(obscure, [head])
    }

    func test_classify_headOnSharpPlane_obscures_evenWithDeepBlur() {
        let kept = CGRect(x: 100, y: 100, width: 80, height: 80)        // band grows by 21 + 20 = 41
        let head = CGRect(x: 190, y: 120, width: 60, height: 60)        // floor 8, blur clears it...
        let (melt, obscure) = DepthOfFieldRenderer.classifyStrangerHeads(
            [head], keptFaceRects: [kept],
            sceneBlurRadius: 42, focusRampRadius: 21)                   // ...but head touches the band
        XCTAssertTrue(melt.isEmpty)
        XCTAssertEqual(obscure, [head])
    }

    // MARK: two-way Refine — a face-only-refined stranger head is FORCE-obscured (ADR-0039 §6)

    /// A refined stranger's head would otherwise MELT (deep bokeh, far from any focal plane), but because its
    /// body is now sharp on the focal plane the head is FORCED to obscure — never trusted to the bokeh alone.
    func test_classify_faceOnlyRefinedHead_forcedObscure_evenWhenDeepBlurWouldMelt() {
        let head = CGRect(x: 200, y: 200, width: 100, height: 100)      // floor 10; 42 >= 10, far away → would melt
        let kept = CGRect(x: 0, y: 0, width: 40, height: 40)
        // Without the refine flag it melts (the existing rule) ...
        let auto = DepthOfFieldRenderer.classifyStrangerHeads(
            [head], keptFaceRects: [kept], sceneBlurRadius: 42, focusRampRadius: 21)
        XCTAssertEqual(auto.melt, [head]); XCTAssertTrue(auto.obscure.isEmpty)
        // ... WITH the refine flag the same head is force-obscured (face stays mosaic'd over the sharp body).
        let refined = DepthOfFieldRenderer.classifyStrangerHeads(
            [head], keptFaceRects: [kept], sceneBlurRadius: 42, focusRampRadius: 21,
            faceOnlyRefinedRects: [head])
        XCTAssertTrue(refined.melt.isEmpty, "a refined head can never melt")
        XCTAssertEqual(refined.obscure, [head], "a refined head is always obscured (fail-closed)")
    }

    // MARK: two-way Refine — render composition: body sharp, FACE still obscured

    /// A spy masker that records the kept-face rects it was handed (to prove the refined stranger's body is
    /// added to the traced-sharp set) and returns a fixed mask.
    private final class RecordingMasker: PersonInstanceMasking {
        var seenKeptRects: [[CGRect]] = []
        let mask: CIImage?
        init(mask: CIImage?) { self.mask = mask }
        func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? {
            seenKeptRects.append(keptFaceRects)
            return mask
        }
    }

    /// The refined stranger's BODY is traced sharp (its rect is added to the masker's kept set) while its HEAD
    /// is force-obscured (handed to the obscurer) and knocked out of the sharp region — body back, face mosaic.
    func test_refinedStranger_bodyTracedSharp_headForceObscured() throws {
        let img = scene()
        // Mask: the kept left half UNION a rect over the refined stranger's BODY (CIImage / bottom-left space;
        // the stranger head is top-left y:8..20, so the body sits below it → top-left y:24..54 = CIImage y:10..40).
        let body = CIImage(color: .white).cropped(to: CGRect(x: 34, y: 10, width: 24, height: 30))
        let mask = body.composited(over: leftHalfMask).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let masker = RecordingMasker(mask: mask)
        let recorder = RecordingObscurer()
        let renderer = DepthOfFieldRenderer(masker: masker, obscurer: recorder)
        let out = try XCTUnwrap(renderer.render(
            original: img, faces: [keptFace, strangerFace], style: .mosaic(.square), quality: .develop,
            depthMap: nil, faceOnlyStrangerRects: [strangerFace.rect])).image

        // WIRING: the refined stranger's rect joined the recognised kept rect in the body-trace set.
        let handed = try XCTUnwrap(masker.seenKeptRects.first)
        XCTAssertTrue(handed.contains(keptFace.rect), "the recognised subject anchors the sharp set")
        XCTAssertTrue(handed.contains(strangerFace.rect), "the refined stranger's BODY is traced sharp too")
        // FACE FLOOR: the refined stranger's head was force-obscured (handed to the obscurer).
        XCTAssertTrue(recorder.receivedBoxes.contains { $0.contains(strangerFace.rect) },
                      "the refined stranger's HEAD is force-obscured — the face never returns")
        // PIXELS: the head region is blurred (knocked out of sharp), a lower body region stays sharp.
        let origHead = pixel(img, x: 46, y: 14), outHead = pixel(out, x: 46, y: 14)
        XCTAssertGreaterThan(abs(Double(outHead[0]) - Double(origHead[0])), 40, "head must be obscured/blurred")
        let origBody = pixel(img, x: 46, y: 44), outBody = pixel(out, x: 46, y: 44)
        for c in 0..<3 {
            XCTAssertEqual(Double(outBody[c]), Double(origBody[c]), accuracy: 28, "the body returns sharp")
        }
    }

    /// ADVERSARIAL: even if the instance mask WRONGLY claims the whole frame is sharp, a refined stranger's
    /// HEAD is still knocked out and obscured — the head protection is the unchanged machinery, so the refine
    /// wiring can never surface the face.
    func test_refinedStranger_headStillObscured_underAllSharpMask_noLeak() throws {
        let img = scene()
        let recorder = RecordingObscurer()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: allSharpMask), obscurer: recorder)
        let out = try XCTUnwrap(renderer.render(
            original: img, faces: [keptFace, strangerFace], style: .mosaic(.square), quality: .develop,
            depthMap: nil, faceOnlyStrangerRects: [strangerFace.rect])).image
        // The head is force-obscured AND its region is blurred despite the all-sharp mask — no face leak.
        XCTAssertTrue(recorder.receivedBoxes.contains { $0.contains(strangerFace.rect) })
        let origHead = pixel(img, x: 46, y: 14), outHead = pixel(out, x: 46, y: 14)
        XCTAssertGreaterThan(abs(Double(outHead[0]) - Double(origHead[0])), 40, "no sharp face leak")
    }

    // MARK: kept-mask completion — never half-in-focus (device-reported fix)

    /// A recognised person with a HOLED instance mask (a seatbelt/hand across the torso) renders
    /// FULLY sharp: the interior hole is filled, so no part of the kept subject melts.
    func test_keptPerson_holedMask_rendersFullySharp() throws {
        let img = checkerScene()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: holedLeftMask),
                                            obscurer: RecordingObscurer())
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace],
                                                style: .mosaic(.square), quality: .develop))
        // The hole centre (top-left ~16,32) is back INSIDE the sharp region — the checkerboard's
        // hard contrast survives (a blurred hole would be a mid grey well past the tolerance).
        let orig = pixel(img, x: 16, y: 32), got = pixel(out, x: 16, y: 32)
        for c in 0..<3 { XCTAssertEqual(Double(got[c]), Double(orig[c]), accuracy: 24) }
    }

    /// A stranger whose region is (wrongly) inside a ragged all-sharp mask is STILL fully blurred —
    /// the completion pass knocks stranger head regions out of the sharp mask (fail-closed privacy),
    /// while a genuine kept region stays sharp.
    func test_strangerInRaggedSharpMask_stillFullyBlurred_noLeak() throws {
        let img = scene()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: allSharpMask),
                                            obscurer: RecordingObscurer())
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace, strangerFace],
                                                style: .mosaic(.square), quality: .develop))
        // Stranger region (checkerboard side) is blurred despite the all-sharp mask — no sharp leak.
        let origS = pixel(img, x: 46, y: 14), outS = pixel(out, x: 46, y: 14)
        XCTAssertGreaterThan(abs(Double(outS[0]) - Double(origS[0])), 40)
        // A genuine kept region (flat red left half, unaffected by blur) stays sharp.
        let origK = pixel(img, x: 8, y: 32), outK = pixel(out, x: 8, y: 32)
        for c in 0..<3 { XCTAssertEqual(Double(outK[c]), Double(origK[c]), accuracy: 6) }
    }

    func test_dofAnonymityFloor_scalesWithFaceWidth_andFloors() {
        XCTAssertEqual(StyleFill.dofAnonymityFloorRadius(faceWidth: 300), 30, accuracy: 0.001)
        XCTAssertEqual(StyleFill.dofAnonymityFloorRadius(faceWidth: 40), 8, accuracy: 0.001) // floored
    }

    func test_noKeptFaces_returnsNil_withoutSegmenting() {
        let masker = StubMasker(mask: leftHalfMask)
        let renderer = DepthOfFieldRenderer(masker: masker, obscurer: RecordingObscurer())
        XCTAssertNil(renderer.render(original: scene(), faces: [strangerFace],
                                     style: .mosaic(.square), quality: .develop))
        XCTAssertEqual(masker.calls, 0)   // nothing to focus on — Vision is not even asked
    }

    func test_maskerFailure_returnsNil_failClosed() {
        let recorder = RecordingObscurer()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: nil), obscurer: recorder)
        XCTAssertNil(renderer.render(original: scene(), faces: [keptFace, strangerFace],
                                     style: .mosaic(.square), quality: .develop))
        XCTAssertTrue(recorder.receivedBoxes.isEmpty)   // no partial render escaped
    }

    func test_noStrangers_skipsTheObscurerPass() throws {
        let recorder = RecordingObscurer()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask),
                                            obscurer: recorder)
        XCTAssertNotNil(renderer.render(original: scene(), faces: [keptFace],
                                        style: .mosaic(.square), quality: .develop))
        XCTAssertTrue(recorder.receivedBoxes.isEmpty)
    }

    func test_sceneBlurRadius_scalesWithResolution_andFloors() {
        XCTAssertEqual(DepthOfFieldRenderer.sceneBlurRadius(forLongestSide: 4032), 42.0)
        XCTAssertEqual(DepthOfFieldRenderer.sceneBlurRadius(forLongestSide: 64), 12.0)
    }
}
