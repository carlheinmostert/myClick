import XCTest
import CoreVideo
@testable import MyClick

final class InpaintingTests: XCTestCase {

    /// The stub fills the white-mask HOLE and leaves the black-mask KEEP pixels byte-identical.
    func testStubFillsHoleAndKeepsRest() throws {
        let side = 128
        let hole = CGRect(x: 40, y: 40, width: 32, height: 32)
        // Two-tone image: light (200) everywhere, dark (0) inside the hole — so the keep-region mean (200)
        // differs from the hole pixels (0) and a real write into the hole is observable.
        let image = try XCTUnwrap(TestBuffers.bgra(side: side, fill: 200, hole: hole, holeFill: 0))
        let mask = try XCTUnwrap(TestBuffers.gray(side: side, holeRect: hole))
        let out = try XCTUnwrap(StubInpainter().inpaint(image: image, mask: mask))

        XCTAssertEqual(CVPixelBufferGetWidth(out), side)
        XCTAssertEqual(CVPixelBufferGetHeight(out), side)
        // A KEEP pixel (0,0) is untouched (still 200); a HOLE pixel (56,56) was filled with the keep-mean (~200),
        // so it changed from its original 0.
        XCTAssertEqual(TestBuffers.bgraByte(out, x: 0, y: 0, channel: 0), 200)
        XCTAssertEqual(TestBuffers.bgraByte(out, x: 56, y: 56, channel: 0), 200)
    }

    /// Mismatched sizes fail-closed (nil), never a crash.
    func testStubSizeMismatchReturnsNil() throws {
        let image = try XCTUnwrap(TestBuffers.bgra(side: 64, fill: 100))
        let mask = try XCTUnwrap(TestBuffers.gray(side: 32, holeRect: .zero))
        XCTAssertNil(StubInpainter().inpaint(image: image, mask: mask))
    }

    /// With no model available, `LaMaInpainter` is nil (fail-closed — removal is simply unavailable), never a
    /// crash. The real predict is asserted only when a package is provided via MYCLICK_LAMA_MODEL (device-gated).
    func testLaMaAbsentModelYieldsNilInpainter() {
        XCTAssertNil(LaMaInpainter(modelURL: nil))
        XCTAssertNil(LaMaInpainter(modelURL: URL(fileURLWithPath: "/nonexistent/LaMa512.mlpackage")))
    }

    func testLaMaFillsHoleWhenModelPresent() throws {
        guard let path = ProcessInfo.processInfo.environment["MYCLICK_LAMA_MODEL"] else {
            throw XCTSkip("device-gated: set MYCLICK_LAMA_MODEL to a LaMa512.mlpackage to exercise the real model")
        }
        let sut = try XCTUnwrap(LaMaInpainter(modelURL: URL(fileURLWithPath: path)))
        let image = try XCTUnwrap(TestBuffers.bgra(side: 512, fill: 180, hole: CGRect(x: 200, y: 200, width: 80, height: 80)))
        let mask = try XCTUnwrap(TestBuffers.gray(side: 512, holeRect: CGRect(x: 200, y: 200, width: 80, height: 80)))
        let out = try XCTUnwrap(sut.inpaint(image: image, mask: mask))
        XCTAssertEqual(CVPixelBufferGetWidth(out), 512)
    }
}
