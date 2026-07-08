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
    private let strangerFace = FaceRecord(rect: CGRect(x: 40, y: 8, width: 12, height: 12),
                                          isMatch: false, isHidden: true,
                                          source: "detected", shape: "rect")
    /// White over the LEFT half — the "kept subject" region of the test scene.
    private var leftHalfMask: CIImage {
        CIImage(color: CIColor.white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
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

    func test_strangerHeads_obscuredAfterSceneBlur() throws {
        let img = scene()
        let recorder = RecordingObscurer()
        let marker = solidGreen(64)
        recorder.result = marker
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask),
                                            obscurer: recorder)
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace, strangerFace],
                                                style: .mosaic(.square), quality: .develop))
        // The obscurer's output IS the final image — proof the styled heads composite LAST
        // (PROTOCOL.md section 7.10: the floor can never be diluted by the scene blur). Tolerance,
        // not exact equality: device-RGB profile matching on the readback rounds a pure 255 green
        // marker to ~249 on some simulators — the structural claim is "green marker, not the
        // blurred scene", which the channel bounds pin.
        let markerPixel = pixel(out, x: 8, y: 32)
        XCTAssertLessThan(Int(markerPixel[0]), 16)        // red ~0
        XCTAssertGreaterThan(Int(markerPixel[1]), 235)    // green ~255 (the obscurer marker)
        XCTAssertLessThan(Int(markerPixel[2]), 16)        // blue ~0
        // It received ONLY the stranger (hidden) rects...
        XCTAssertEqual(recorder.receivedBoxes, [[strangerFace.rect]])
        // ...and the image it received was ALREADY scene-blurred (the bokeh ran first).
        let received = try XCTUnwrap(recorder.receivedImages.first)
        let origR = pixel(img, x: 56, y: 32), recR = pixel(received, x: 56, y: 32)
        XCTAssertGreaterThan(abs(Double(recR[0]) - Double(origR[0])), 40)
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
