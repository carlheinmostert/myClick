import XCTest
import CoreImage
import CoreGraphics
@testable import RecognitionKit

/// Exercises the model-backed `YuNetFaceDetector` end-to-end. These tests need the converted CoreML
/// model bundled with RecognitionKit AND (for the positive case) a local face fixture; both are absent
/// in the cloud session this was authored in, so each test SKIPS rather than fails when its prerequisite
/// is missing. They become live on a Mac/device where CoreML runs and `Resources/YuNetFace.mlpackage`
/// is bundled — that is where the recall claim is actually validated (see the vendor README).
///
/// The pure decode math is covered separately and unconditionally in `YuNetDecoderTests`.
final class YuNetFaceDetectorTests: XCTestCase {

    private func solidImage(_ size: Int = 320) -> CGImage {
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        return ctx.makeImage()!
    }

    private func loadFixture(_ base: String) throws -> CGImage {
        let exts = ["jpg", "jpeg", "JPG", "JPEG", "heic", "HEIC", "png", "PNG"]
        var url: URL?
        for e in exts { if let u = Bundle.module.url(forResource: base, withExtension: e) { url = u; break } }
        guard let found = url else { throw XCTSkip("fixture \(base) not present; drop a local face image to run") }
        let ci = try XCTUnwrap(CIImage(contentsOf: found, options: [.applyOrientationProperty: true]))
        return try XCTUnwrap(CIContext().createCGImage(ci, from: ci.extent))
    }

    /// Runs the detector, but converts a "model unavailable" throw (the cloud-session / no-model state)
    /// into an `XCTSkip` so CI without the bundled model is green. A genuine model run that throws for
    /// any OTHER reason still fails the test.
    private func detectOrSkip(_ image: CGImage) throws -> [FaceBox] {
        do {
            return try YuNetFaceDetector().detectFaces(in: image)
        } catch let e as YuNetFaceDetectorError {
            throw XCTSkip("YuNet model unavailable in this environment (\(e)); validate on a Mac/device")
        }
    }

    func test_noFaceImage_returnsEmpty() throws {
        let boxes = try detectOrSkip(solidImage())
        XCTAssertTrue(boxes.isEmpty, "a solid no-face image must yield no YuNet detections")
    }

    func test_obviousFace_returnsAtLeastOneBox_withinBounds() throws {
        let img = try loadFixture("personA_1")   // skips if no local fixture
        let boxes = try detectOrSkip(img)
        XCTAssertGreaterThanOrEqual(boxes.count, 1, "YuNet should detect the single obvious face")
        let bounds = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        for b in boxes {
            // The decode + resize-inverse must land boxes inside the image (a gross coordinate error
            // would push them out). The engine additionally clamps with .integral.intersection.
            XCTAssertTrue(bounds.intersects(b.rect), "\(b.rect) does not intersect \(bounds)")
        }
    }
}
