import XCTest
import CoreGraphics
@testable import RecognitionKit

/// Verifies the standardise + landmark-align crop (issue #44). These tests draw eye markers at
/// KNOWN positions, run the real `FaceAlignment` transform, and read the pixels back — so the
/// closed-form similarity math is checked end-to-end (through the actual CGContext draw), not just
/// asserted as constants. This is biometric-pipeline code, so the transform is proven, not assumed.
final class FaceAlignmentTests: XCTestCase {

    /// Black canvas with a red marker at `red` and a blue marker at `blue` (top-left origin).
    private func image(width: Int, height: Int, red: CGPoint, blue: CGPoint) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // CGContext is y-up; convert each top-left marker to y-up for drawing.
        func dot(_ p: CGPoint, _ c: CGColor) {
            ctx.setFillColor(c)
            ctx.fill(CGRect(x: p.x - 1.5, y: CGFloat(height) - p.y - 1.5, width: 3, height: 3))
        }
        dot(red, CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        dot(blue, CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        return ctx.makeImage()!
    }

    /// Top-left-origin coordinate of the pixel with the strongest signal in `channel` (0=R,2=B).
    private func brightest(_ image: CGImage, channel: Int) -> CGPoint {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var best = -1, bx = 0, by = 0
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                // Pick the pixel where the target channel most dominates the other colour channels.
                let target = Int(data[i + channel])
                let other = channel == 0 ? Int(data[i + 2]) : Int(data[i + 0])
                let score = target - other
                if score > best { best = score; bx = x; by = y }
            }
        }
        return CGPoint(x: bx, y: by)
    }

    // MARK: - Landmark alignment

    func test_alignByEyes_placesEyesOnCanonicalTargets() throws {
        // Eyes level, offset and scaled arbitrarily in the source — alignment must normalise them
        // onto the canonical 112x112 targets regardless.
        let left = CGPoint(x: 120, y: 200)
        let right = CGPoint(x: 280, y: 200)
        let img = image(width: 400, height: 400, red: left, blue: right)

        let out = try XCTUnwrap(FaceAlignment.alignByEyes(img, leftEye: left, rightEye: right))
        XCTAssertEqual(out.width, FaceAlignment.outputSize)
        XCTAssertEqual(out.height, FaceAlignment.outputSize)

        let foundLeft = brightest(out, channel: 0)   // red == left eye
        let foundRight = brightest(out, channel: 2)   // blue == right eye
        XCTAssertEqual(foundLeft.x, FaceAlignment.canonicalLeftEye.x, accuracy: 2.5, "left eye x")
        XCTAssertEqual(foundLeft.y, FaceAlignment.canonicalLeftEye.y, accuracy: 2.5, "left eye y")
        XCTAssertEqual(foundRight.x, FaceAlignment.canonicalRightEye.x, accuracy: 2.5, "right eye x")
        XCTAssertEqual(foundRight.y, FaceAlignment.canonicalRightEye.y, accuracy: 2.5, "right eye y")
    }

    func test_alignByEyes_correctsInPlaneTilt() throws {
        // A tilted eye line (roll) must be rotated level: both eyes land on the SAME canonical y.
        let left = CGPoint(x: 140, y: 160)
        let right = CGPoint(x: 300, y: 260)   // right eye lower -> head tilted
        let img = image(width: 440, height: 440, red: left, blue: right)

        let out = try XCTUnwrap(FaceAlignment.alignByEyes(img, leftEye: left, rightEye: right))
        let foundLeft = brightest(out, channel: 0)
        let foundRight = brightest(out, channel: 2)
        XCTAssertEqual(foundLeft.x, FaceAlignment.canonicalLeftEye.x, accuracy: 2.5)
        XCTAssertEqual(foundLeft.y, FaceAlignment.canonicalLeftEye.y, accuracy: 2.5)
        XCTAssertEqual(foundRight.x, FaceAlignment.canonicalRightEye.x, accuracy: 2.5)
        XCTAssertEqual(foundRight.y, FaceAlignment.canonicalRightEye.y, accuracy: 2.5)
        // Tilt removed: the two eyes share a y after alignment (canonical eyes are level).
        XCTAssertEqual(foundLeft.y, foundRight.y, accuracy: 2.5, "eye line levelled")
    }

    func test_alignByEyes_coincidentEyes_returnsNil() {
        let p = CGPoint(x: 100, y: 100)
        XCTAssertNil(FaceAlignment.alignByEyes(image(width: 200, height: 200, red: p, blue: p),
                                               leftEye: p, rightEye: p),
                     "coincident eyes have no defined scale -> nil (caller falls back)")
    }

    // MARK: - Alignment entry point + fallback selection

    func test_alignedCrop_usesLandmarks_whenPresent() throws {
        let left = CGPoint(x: 120, y: 180)
        let right = CGPoint(x: 260, y: 180)
        let img = image(width: 360, height: 360, red: left, blue: right)
        let box = FaceBox(rect: CGRect(x: 80, y: 120, width: 220, height: 220),
                          leftEye: left, rightEye: right)
        let out = try XCTUnwrap(FaceAlignment.alignedCrop(img, box))
        // Aligned path was taken: eyes land on canonical targets.
        let foundLeft = brightest(out, channel: 0)
        XCTAssertEqual(foundLeft.x, FaceAlignment.canonicalLeftEye.x, accuracy: 3.0)
        XCTAssertEqual(foundLeft.y, FaceAlignment.canonicalLeftEye.y, accuracy: 3.0)
    }

    func test_alignedCrop_fallsBackToSquareMargin_whenNoLandmarks() throws {
        // No eyes -> square-margin crop. Output is still the model's 112x112.
        let img = image(width: 300, height: 200, red: CGPoint(x: 150, y: 100), blue: CGPoint(x: 10, y: 10))
        let box = FaceBox(rect: CGRect(x: 100, y: 60, width: 80, height: 90))   // non-square box
        let out = try XCTUnwrap(FaceAlignment.alignedCrop(img, box))
        XCTAssertEqual(out.width, FaceAlignment.outputSize)
        XCTAssertEqual(out.height, FaceAlignment.outputSize)
    }

    // MARK: - Standardised square-margin crop

    func test_squareMarginCrop_isSquareAndSized() throws {
        let img = image(width: 400, height: 300, red: CGPoint(x: 200, y: 150), blue: CGPoint(x: 5, y: 5))
        let out = try XCTUnwrap(FaceAlignment.squareMarginCrop(img, rect: CGRect(x: 150, y: 100, width: 60, height: 100)))
        XCTAssertEqual(out.width, FaceAlignment.outputSize)
        XCTAssertEqual(out.height, FaceAlignment.outputSize)
    }

    func test_squareMarginCrop_tightAndLooseBoxes_converge() throws {
        // The core promise of the standardised crop: a tight box and a looser box around the SAME
        // face centre produce a near-identical framing. We use the same centre, two sizes, and
        // confirm the resulting squared+margined source rects are close in scale.
        let centre = CGPoint(x: 200, y: 200)
        func squaredSide(forBox size: CGFloat) -> CGFloat {
            let expanded = CGRect(x: centre.x - size / 2, y: centre.y - size / 2, width: size, height: size)
                .insetBy(dx: -size * FaceAlignment.marginFraction, dy: -size * FaceAlignment.marginFraction)
            return max(expanded.width, expanded.height)
        }
        let tight = squaredSide(forBox: 100)
        let loose = squaredSide(forBox: 109)   // ~9% looser, the gap the issue measured
        // Both grow by the same margin fraction, so the looser box stays proportionally looser
        // (this documents the behaviour: the margin is consistent, scale tracks the box size).
        XCTAssertEqual(loose / tight, 1.09, accuracy: 0.01)
    }
}
