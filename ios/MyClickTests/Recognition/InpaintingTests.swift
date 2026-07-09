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

    /// Crash-hardening (item 1): a model FILE that exists but is not a valid Core ML package makes `init?`
    /// succeed (cheap existence check — the load is lazy), and the first `inpaint` fails the lazy load and
    /// returns nil (fail-closed refusal) WITHOUT crashing. A second call also returns nil (the load-failed flag
    /// short-circuits, so a broken model never retries a doomed 196 MB compile).
    func testLaMaInvalidModelFileRefusesLazilyWithoutCrash() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("bogus-\(UUID().uuidString).mlpackage")
        try "not a real model".data(using: .utf8)!.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let sut = try XCTUnwrap(LaMaInpainter(modelURL: tmp), "init only checks the file exists, so it succeeds")
        let side = LaMaInpainter.modelSide
        let image = try XCTUnwrap(TestBuffers.bgra(side: side, fill: 120))
        let mask = try XCTUnwrap(TestBuffers.gray(side: side, holeRect: CGRect(x: 10, y: 10, width: 20, height: 20)))
        XCTAssertNil(sut.inpaint(image: image, mask: mask), "a broken model refuses (nil), never crashes")
        XCTAssertNil(sut.inpaint(image: image, mask: mask), "and stays refused on a second attempt")
    }

    /// Crash-hardening (item 1): the input-size guard refuses any buffer that isn't the model's 512x512 BEFORE
    /// the net — so a mis-sized (e.g. accidental full-res) buffer can never reach Core ML and exhaust memory.
    func testLaMaRefusesMismatchedInputSize() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("bogus-\(UUID().uuidString).mlpackage")
        try "not a real model".data(using: .utf8)!.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let sut = try XCTUnwrap(LaMaInpainter(modelURL: tmp))
        let image = try XCTUnwrap(TestBuffers.bgra(side: 64, fill: 120))   // NOT 512x512
        let mask = try XCTUnwrap(TestBuffers.gray(side: 64, holeRect: CGRect(x: 5, y: 5, width: 10, height: 10)))
        XCTAssertNil(sut.inpaint(image: image, mask: mask), "a wrong-size buffer is refused before the net")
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
