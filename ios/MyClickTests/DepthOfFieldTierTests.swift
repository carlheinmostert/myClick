import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

/// Mode A depth-guided DoF tier selection, fail-closed fallback, and mask+depth composite
/// (`docs/superpowers/specs/2026-07-09-mode-a-depth-guided-dof-design.md`).
final class DepthOfFieldTierTests: XCTestCase {

    private final class StubMasker: PersonInstanceMasking {
        var mask: CIImage?
        init(mask: CIImage?) { self.mask = mask }
        func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? { mask }
    }

    private final class PassObscurer: ImageObscuring {
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
    }

    private func checkerScene(side: Int = 64) -> CGImage {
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

    private func leftHalfMask(side: Int = 64) -> CIImage {
        CIImage(color: CIColor.white).cropped(to: CGRect(x: 0, y: 0, width: side / 2, height: side))
    }

    private func disparityMap(matching side: Int) -> CaptureDepthMap {
        // Near on the left (kept), far on the right (background).
        var samples = [Float](repeating: 0, count: side * side)
        for y in 0..<side {
            for x in 0..<side {
                samples[y * side + x] = x < side / 2 ? 2.0 : 0.2
            }
        }
        return CaptureDepthMap(width: side, height: side, format: .disparityFloat32, samples: samples)
    }

    private let keptFace = FaceRecord(rect: CGRect(x: 4, y: 4, width: 12, height: 12),
                                      isMatch: true, isHidden: false,
                                      source: "detected", shape: "rect")
    private let farStranger = FaceRecord(rect: CGRect(x: 40, y: 8, width: 12, height: 12),
                                         isMatch: false, isHidden: true,
                                         source: "detected", shape: "rect")

    // MARK: tier selection (pure)

    func test_selectTier_nilDepth_isSegmentation() {
        XCTAssertEqual(DepthOfFieldRenderer.selectTier(depthMap: nil,
                                                       imageSize: CGSize(width: 64, height: 64)),
                       .segmentation)
    }

    func test_selectTier_sizeMismatch_isSegmentation() {
        let map = disparityMap(matching: 32)
        XCTAssertEqual(DepthOfFieldRenderer.selectTier(depthMap: map,
                                                       imageSize: CGSize(width: 64, height: 64)),
                       .segmentation)
    }

    func test_selectTier_validMatching_isDepthGuided() {
        let map = disparityMap(matching: 64)
        XCTAssertEqual(DepthOfFieldRenderer.selectTier(depthMap: map,
                                                       imageSize: CGSize(width: 64, height: 64)),
                       .depthGuided)
    }

    // MARK: render fallback + composite

    func test_render_withoutDepth_reportsSegmentationTier() throws {
        let img = checkerScene()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask()),
                                            obscurer: PassObscurer())
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace, farStranger],
                                                style: .mosaic(.square), quality: .develop,
                                                depthMap: nil))
        XCTAssertEqual(out.tier, .segmentation)
    }

    func test_render_mismatchedDepth_fallsBackToSegmentation() throws {
        let img = checkerScene(side: 64)
        let wrong = disparityMap(matching: 32)
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask()),
                                            obscurer: PassObscurer())
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace],
                                                style: .mosaic(.square), quality: .develop,
                                                depthMap: wrong))
        XCTAssertEqual(out.tier, .segmentation)
    }

    func test_render_validDepth_reportsDepthGuidedTier_keptStaysSharp() throws {
        let img = checkerScene(side: 64)
        let depth = disparityMap(matching: 64)
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask()),
                                            obscurer: PassObscurer())
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace, farStranger],
                                                style: .mosaic(.square), quality: .develop,
                                                depthMap: depth))
        XCTAssertEqual(out.tier, .depthGuided)
        // Kept region (left) should stay near-original; right should blur.
        let origL = pixel(img, x: 8, y: 32), outL = pixel(out.image, x: 8, y: 32)
        for c in 0..<3 { XCTAssertEqual(Double(outL[c]), Double(origL[c]), accuracy: 8) }
        let origR = pixel(img, x: 56, y: 32), outR = pixel(out.image, x: 56, y: 32)
        XCTAssertGreaterThan(abs(Double(outR[0]) - Double(origR[0])), 20)
    }

    func test_classify_depthLocalRadius_missingFailsClosedToObscure() {
        let head = CGRect(x: 200, y: 200, width: 100, height: 100)
        let (melt, obscure) = DepthOfFieldRenderer.classifyStrangerHeads(
            [head], keptFaceRects: [CGRect(x: 0, y: 0, width: 40, height: 40)],
            sceneBlurRadius: 42, focusRampRadius: 21, localRadii: [nil])
        XCTAssertTrue(melt.isEmpty)
        XCTAssertEqual(obscure, [head])
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y),
                                   width: image.width, height: image.height))
        return data
    }
}
