import XCTest
import CoreImage
import CoreGraphics
@testable import RecognitionKit

final class FaceDetectorTests: XCTestCase {
    /// Loads a fixture by base name across HEIC/JPEG/PNG, applies EXIF orientation
    /// (camera HEICs are often rotated), and SKIPS the test if the file is absent.
    private func loadFixture(_ base: String) throws -> CGImage {
        let exts = ["jpg", "jpeg", "JPG", "JPEG", "heic", "HEIC", "png", "PNG"]
        var url: URL?
        for e in exts {
            if let u = Bundle.module.url(forResource: base, withExtension: e) { url = u; break }
        }
        guard let found = url else {
            throw XCTSkip("fixture \(base) not present; drop local face images to run this test")
        }
        let ci = try XCTUnwrap(CIImage(contentsOf: found, options: [.applyOrientationProperty: true]))
        let ctx = CIContext()
        return try XCTUnwrap(ctx.createCGImage(ci, from: ci.extent))
    }

    func test_detectsOneFace_inSingleFaceImage() throws {
        // Lift the fixture load to a top-level `try` so a missing fixture's XCTSkip propagates as a SKIP
        // instead of being caught (and recorded as a failure) by the enclosing throwing assertion.
        let img = try loadFixture("personA_1")
        let boxes = try FaceDetector().detectFaces(in: img)
        XCTAssertEqual(boxes.count, 1)
    }

    func test_returnsEmpty_forNoFaceImage() throws {
        let img = try loadFixture("noface")
        let boxes = try FaceDetector().detectFaces(in: img)
        XCTAssertTrue(boxes.isEmpty)
    }

    func test_boxesAreWithinImageBounds() throws {
        let img = try loadFixture("personA_1")
        let bounds = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        let boxes = try FaceDetector().detectFaces(in: img)
        XCTAssertFalse(boxes.isEmpty)
        for b in boxes {
            XCTAssertTrue(bounds.contains(b.rect), "\(b.rect) escapes \(bounds)")
        }
    }

    func test_detectedFaceCarriesPose() throws {
        let img = try loadFixture("personA_1")
        let box = try XCTUnwrap(FaceDetector().detectFaces(in: img).first)
        XCTAssertNotNil(box.yaw)
        XCTAssertNotNil(box.pitch)
    }
}
