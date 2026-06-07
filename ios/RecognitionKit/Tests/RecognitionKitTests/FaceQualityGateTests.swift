import XCTest
import CoreGraphics
@testable import RecognitionKit

final class FaceQualityGateTests: XCTestCase {

    // MARK: Image builders

    /// A flat, single-colour image: no high-frequency content, so its Laplacian variance is ~0.
    private func flatImage(width: Int = 96, height: Int = 96, gray: CGFloat = 0.5) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    /// A high-contrast checkerboard: maximal high-frequency content, so its Laplacian variance is high.
    private func checkerboard(width: Int = 96, height: Int = 96, cell: Int = 4) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for y in stride(from: 0, to: height, by: cell) {
            for x in stride(from: 0, to: width, by: cell) {
                let on = ((x / cell) + (y / cell)) % 2 == 0
                let v: CGFloat = on ? 1 : 0
                ctx.setFillColor(CGColor(red: v, green: v, blue: v, alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
            }
        }
        return ctx.makeImage()!
    }

    // MARK: Sharpness

    func test_flatImageScoresNearlyZeroSharpness() {
        let gate = FaceQualityGate()
        XCTAssertLessThan(gate.sharpness(of: flatImage()), 1.0)
    }

    func test_checkerboardScoresHighSharpness() {
        let gate = FaceQualityGate()
        XCTAssertGreaterThan(gate.sharpness(of: checkerboard()), gate.minSharpness)
    }

    func test_sharpIsRelativeFlatBelowCheckerboard() {
        let gate = FaceQualityGate()
        XCTAssertFalse(gate.cropIsSharp(flatImage()))
        XCTAssertTrue(gate.cropIsSharp(checkerboard()))
    }

    // MARK: Face size (pure geometry)

    func test_largeFacePassesSizeGate() {
        let gate = FaceQualityGate(minFaceFraction: 0.18)
        // Face short side 200 of a 1000-short-side frame = 0.20 >= 0.18.
        let face = CGRect(x: 0, y: 0, width: 200, height: 200)
        XCTAssertTrue(gate.faceIsLargeEnough(faceRect: face, frameSize: CGSize(width: 1000, height: 1500)))
    }

    func test_tinyFaceFailsSizeGate() {
        let gate = FaceQualityGate(minFaceFraction: 0.18)
        // Face short side 80 of a 1000-short-side frame = 0.08 < 0.18.
        let face = CGRect(x: 0, y: 0, width: 80, height: 80)
        XCTAssertFalse(gate.faceIsLargeEnough(faceRect: face, frameSize: CGSize(width: 1000, height: 1500)))
    }

    func test_zeroFrameSizeFailsClosed() {
        let gate = FaceQualityGate()
        let face = CGRect(x: 0, y: 0, width: 50, height: 50)
        XCTAssertFalse(gate.faceIsLargeEnough(faceRect: face, frameSize: .zero))
    }
}
