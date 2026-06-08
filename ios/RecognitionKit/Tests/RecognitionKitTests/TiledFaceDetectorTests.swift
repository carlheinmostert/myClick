import XCTest
import CoreImage
import CoreGraphics
@testable import RecognitionKit

final class TiledFaceDetectorTests: XCTestCase {
    private func loadFixture(_ base: String) throws -> CGImage {
        let exts = ["jpg", "jpeg", "JPG", "JPEG", "heic", "HEIC", "png", "PNG"]
        var url: URL?
        for e in exts { if let u = Bundle.module.url(forResource: base, withExtension: e) { url = u; break } }
        guard let found = url else { throw XCTSkip("fixture \(base) not present") }
        let ci = try XCTUnwrap(CIImage(contentsOf: found, options: [.applyOrientationProperty: true]))
        return try XCTUnwrap(CIContext().createCGImage(ci, from: ci.extent))
    }

    func test_findsTheSingleFace_withoutDuplicates() throws {
        // personA_1 has exactly one face. Tiling sees it in the full pass and in overlapping
        // tiles; NMS must collapse those to ONE box (not an inflated count).
        // Lift the fixture load to a top-level `try` so a missing fixture's XCTSkip propagates as a
        // SKIP instead of being caught (and recorded as a failure) by the enclosing throwing call.
        let img = try loadFixture("personA_1")
        let boxes = try TiledFaceDetector().detectFaces(in: img)
        XCTAssertEqual(boxes.count, 1)
    }

    func test_boxesWithinBounds() throws {
        let img = try loadFixture("personA_1")
        let bounds = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        for b in try TiledFaceDetector().detectFaces(in: img) {
            XCTAssertTrue(bounds.contains(b.rect), "\(b.rect) escapes \(bounds)")
        }
    }

    func test_noFaceImageReturnsEmpty() throws {
        let img = try loadFixture("noface")
        XCTAssertTrue(try TiledFaceDetector().detectFaces(in: img).isEmpty)
    }
}
