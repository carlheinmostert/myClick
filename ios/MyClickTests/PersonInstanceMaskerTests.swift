import XCTest
import CoreGraphics
import CoreVideo
import CoreImage
@testable import MyClick

final class PersonInstanceMaskerTests: XCTestCase {

    // MARK: helpers

    /// A OneComponent8 label map whose pixel values come from `fill(x, y)` (top-left origin —
    /// the same row order Vision's `instanceMask` buffer uses).
    private func labelMap(width: Int, height: Int, fill: (Int, Int) -> UInt8) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                            kCVPixelFormatType_OneComponent8, nil, &buffer)
        let map = buffer!
        CVPixelBufferLockBaseAddress(map, [])
        let base = CVPixelBufferGetBaseAddress(map)!.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(map)
        for y in 0..<height {
            for x in 0..<width { base[y * bytesPerRow + x] = fill(x, y) }
        }
        CVPixelBufferUnlockBaseAddress(map, [])
        return map
    }

    /// A featureless grey image — real Vision finds no person instances in it, so it drives the
    /// fail-closed nil paths without any bundle fixture.
    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    // MARK: label-map association (pure logic, synthetic buffers)

    func test_bestInstance_picksDominantLabelUnderFaceBox() {
        // Instance 1 fills the left half of the map, instance 2 the right half.
        let map = labelMap(width: 100, height: 100) { x, _ in x < 50 ? 1 : 2 }
        // Face box over the LEFT region of a 1000x1000 image (top-left pixel coords).
        let (instance, coverage) = PersonInstanceMasker.bestInstance(
            forFaceRect: CGRect(x: 100, y: 400, width: 200, height: 200),
            imageSize: CGSize(width: 1000, height: 1000),
            labelMap: map, instances: IndexSet([1, 2]))
        XCTAssertEqual(instance, 1)
        XCTAssertGreaterThan(coverage, 0.9)
    }

    func test_bestInstance_ignoresLabelsOutsideInstanceSet() {
        let map = labelMap(width: 50, height: 50) { _, _ in 3 }
        let (instance, _) = PersonInstanceMasker.bestInstance(
            forFaceRect: CGRect(x: 0, y: 0, width: 500, height: 500),
            imageSize: CGSize(width: 500, height: 500),
            labelMap: map, instances: IndexSet([1, 2]))
        XCTAssertNil(instance)
    }

    func test_bestInstance_backgroundOnly_returnsNoInstance() {
        let map = labelMap(width: 50, height: 50) { _, _ in 0 }
        let (instance, coverage) = PersonInstanceMasker.bestInstance(
            forFaceRect: CGRect(x: 10, y: 10, width: 100, height: 100),
            imageSize: CGSize(width: 500, height: 500),
            labelMap: map, instances: IndexSet([1]))
        XCTAssertNil(instance)
        XCTAssertEqual(coverage, 0)
    }

    // MARK: cap-mitigation decision (pure)

    func test_capMitigation_firesOnlyAtTheCapWithUnmatchedFaces() {
        XCTAssertTrue(PersonInstanceMasker.capMitigationNeeded(instanceCount: 4, unmatchedKeptCount: 1))
        XCTAssertFalse(PersonInstanceMasker.capMitigationNeeded(instanceCount: 3, unmatchedKeptCount: 1))
        XCTAssertFalse(PersonInstanceMasker.capMitigationNeeded(instanceCount: 4, unmatchedKeptCount: 0))
    }

    // MARK: fail-closed against real Vision

    /// No people in frame -> nil (Vision returns no instances). If the simulator cannot run the
    /// instance model at all, the perform throws and the masker STILL returns nil — the fail-closed
    /// contract is what this pins, on every runner.
    func test_keptUnionMask_noPeople_returnsNil() {
        let masker = PersonInstanceMasker()
        XCTAssertNil(masker.keptUnionMask(in: blank(96),
                                          keptFaceRects: [CGRect(x: 8, y: 8, width: 32, height: 32)]))
    }

    func test_keptUnionMask_emptyKeptSet_returnsNil() {
        XCTAssertNil(PersonInstanceMasker().keptUnionMask(in: blank(96), keptFaceRects: []))
    }
}
