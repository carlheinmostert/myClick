import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

/// The whole-person melt used under a softened (DoF) render: face-focused obscure first, then a whole-body
/// melt into scene-blur bokeh. Coverage is NEVER less than today's face obscure — the fail-closed guarantee.
final class WholePersonObscurerTests: XCTestCase {

    // MARK: doubles

    private final class StubMasker: PersonInstanceMasking {
        var mask: CIImage?
        init(mask: CIImage?) { self.mask = mask }
        func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? { mask }
    }

    /// Records the boxes it was asked to face-obscure, and returns the input unchanged — so the melt is
    /// isolated (step 1 is a provable no-op on the pixels) while we still assert it was invoked.
    private final class RecordingObscurer: ImageObscuring {
        var receivedBoxes: [[CGRect]] = []
        var returnNil = false
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            receivedBoxes.append(boxes)
            return returnNil ? nil : image
        }
    }

    // MARK: fixtures

    /// Full-frame 4-px checkerboard — high frequency everywhere, so a melt (blur) is measurable in any region.
    private func checkerScene(_ side: Int = 128) -> CGImage {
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

    // MARK: fail-closed geometry (pure — coverage never shrinks)

    /// The fail-closed whole-person box STRICTLY CONTAINS the face rect and extends DOWN into the torso, so
    /// melt coverage is never less than the face-focused obscure even when body segmentation returns nothing.
    func test_failClosedRegion_strictlyContainsFace_andExtendsToTorso() {
        let face = CGRect(x: 100, y: 100, width: 40, height: 40)
        let region = WholePersonObscurer.failClosedRegion(forFaceRect: face)
        XCTAssertTrue(region.contains(face), "fail-closed region must contain the whole face rect")
        XCTAssertLessThan(region.minX, face.minX, "grows sideways (shoulders)")
        XCTAssertGreaterThan(region.maxX, face.maxX)
        XCTAssertLessThan(region.minY, face.minY, "grows up (crown)")
        XCTAssertGreaterThan(region.maxY, face.maxY + face.height * 3,
                             "extends well below the face into the torso")
    }

    // MARK: render

    /// Even when body segmentation returns NIL (fail-closed), the torso region BELOW the face is melted —
    /// the person is obscured whole-body, not just at the head. Face obscure is a no-op recorder here, so any
    /// blur measured in the torso comes purely from the whole-body melt.
    func test_torsoMelts_evenWhenSegmentationFails_failClosed() throws {
        let img = checkerScene()
        let recorder = RecordingObscurer()
        let subject = WholePersonObscurer(masker: StubMasker(mask: nil), faceObscurer: recorder)
        let face = CGRect(x: 40, y: 10, width: 20, height: 20)   // face near the top; torso extends downward
        let out = try XCTUnwrap(subject.obscure(img, faceRects: [face],
                                                style: .mosaic(.square), quality: .develop))
        // Face-focused obscure WAS invoked (today's coverage is never skipped).
        XCTAssertEqual(recorder.receivedBoxes, [[face]])
        // A point deep in the torso (well below the face, inside the fail-closed region) is melted: the
        // checkerboard's hard contrast is gone.
        let region = WholePersonObscurer.failClosedRegion(forFaceRect: face)
        let tx = Int(face.midX), ty = Int(min(CGFloat(img.height) - 2, face.maxY + face.height * 2))
        XCTAssertTrue(region.contains(CGPoint(x: tx, y: ty)), "torso sample sits inside the fail-closed region")
        let orig = pixel(img, x: tx, y: ty), got = pixel(out, x: tx, y: ty)
        XCTAssertGreaterThan(abs(Double(got[0]) - Double(orig[0])), 40, "torso must be melted (blurred)")
    }

    /// A region far from any person stays sharp — the melt is confined to the person's whole-body coverage.
    func test_backgroundAwayFromPerson_staysSharp() throws {
        let img = checkerScene()
        let subject = WholePersonObscurer(masker: StubMasker(mask: nil), faceObscurer: RecordingObscurer())
        let face = CGRect(x: 10, y: 10, width: 16, height: 16)   // person hugs the top-left
        let out = try XCTUnwrap(subject.obscure(img, faceRects: [face],
                                                style: .mosaic(.square), quality: .develop))
        // Bottom-right corner is nowhere near the person — its high-frequency checkerboard survives.
        let region = WholePersonObscurer.failClosedRegion(forFaceRect: face)
        let bx = 120, by = 120
        XCTAssertFalse(region.contains(CGPoint(x: bx, y: by)))
        let orig = pixel(img, x: bx, y: by), got = pixel(out, x: bx, y: by)
        for c in 0..<3 { XCTAssertEqual(Double(got[c]), Double(orig[c]), accuracy: 24) }
    }

    /// FAIL-CLOSED bail: if the underlying face obscure itself fails, the whole thing returns nil — the
    /// caller must never show a clear copy.
    func test_faceObscureFailure_returnsNil() {
        let recorder = RecordingObscurer(); recorder.returnNil = true
        let subject = WholePersonObscurer(masker: StubMasker(mask: nil), faceObscurer: recorder)
        XCTAssertNil(subject.obscure(checkerScene(), faceRects: [CGRect(x: 10, y: 10, width: 20, height: 20)],
                                     style: .mosaic(.square), quality: .develop))
    }

    /// An empty face set is a no-op (the input image is returned unchanged).
    func test_emptyFaces_returnsInputUnchanged() {
        let img = checkerScene(32)
        let subject = WholePersonObscurer(masker: StubMasker(mask: nil), faceObscurer: RecordingObscurer())
        XCTAssertEqual(subject.obscure(img, faceRects: [], style: .mosaic(.square), quality: .develop)?.width,
                       img.width)
    }
}
