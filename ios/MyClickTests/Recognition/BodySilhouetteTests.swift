import XCTest
import CoreGraphics
import CoreVideo
@testable import MyClick

/// Remove-person v2 (change f + g): the WHOLE-BODY silhouette geometry the loupe outlines + hit-tests. The
/// device-truth part is Vision's segmentation (`RemovableBodySilhouetter`); THESE tests pin the pure geometry it
/// feeds — the mask is the FULL instance silhouette (not a head crop), point-in-mask hit-testing works anywhere
/// on the body, and the topmost body wins an overlap.
final class BodySilhouetteTests: XCTestCase {

    /// A OneComponent8 label map whose pixel values come from `fill(x, y)` — the same top-left row order Vision's
    /// `instanceMask` buffer uses (mirrors `PersonInstanceMaskerTests`).
    private func labelMap(width: Int, height: Int, fill: (Int, Int) -> UInt8) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_OneComponent8, nil, &buffer)
        let map = buffer!
        CVPixelBufferLockBaseAddress(map, [])
        let base = CVPixelBufferGetBaseAddress(map)!.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(map)
        for y in 0..<height { for x in 0..<width { base[y * bytesPerRow + x] = fill(x, y) } }
        CVPixelBufferUnlockBaseAddress(map, [])
        return map
    }

    // MARK: mask = FULL INSTANCE SILHOUETTE, not a head crop (change f)

    func test_fromLabelMap_capturesTheWholeBodyNotJustTheHead() {
        // Instance 1 is a TALL standing body: a narrow column spanning almost the full height (rows 10..90 of a
        // 100-tall map), where a face box would only be the top ~10%. The silhouette must span the whole body.
        let map = labelMap(width: 100, height: 100) { x, y in
            (x >= 40 && x < 60 && y >= 10 && y < 90) ? 1 : 0
        }
        let imageSize = CGSize(width: 1000, height: 1000)
        let silhouette = BodySilhouette.fromLabelMap(instanceLabel: 1, labelMap: map, imageSize: imageSize)
        let s = try! XCTUnwrap(silhouette)

        // The bbox spans the whole body height (~800px of the 1000px image), FAR taller than a head crop.
        XCTAssertEqual(s.bbox.minY, 100, accuracy: 12)   // row 10 -> ~100px
        XCTAssertEqual(s.bbox.maxY, 900, accuracy: 12)   // row 90 -> ~900px
        XCTAssertGreaterThan(s.bbox.height, 700, "the silhouette must be the whole body, not a head-sized crop")

        // A point low on the BODY (near the feet) is inside the mask — proof the erase target reaches past the head.
        XCTAssertTrue(s.contains(CGPoint(x: 500, y: 850)))
        // The head region (top of the body) is also inside.
        XCTAssertTrue(s.contains(CGPoint(x: 500, y: 150)))
        // Off to the side (not on the narrow body) is outside.
        XCTAssertFalse(s.contains(CGPoint(x: 200, y: 500)))
    }

    func test_fromLabelMap_absentLabel_returnsNil() {
        let map = labelMap(width: 40, height: 40) { _, _ in 0 }
        XCTAssertNil(BodySilhouette.fromLabelMap(instanceLabel: 1, labelMap: map,
                                                 imageSize: CGSize(width: 400, height: 400)))
    }

    // MARK: point-in-mask hit-testing (change g)

    func test_contains_pointInMaskInsideAndOutside() {
        // A solid block instance in the RIGHT half.
        let map = labelMap(width: 100, height: 100) { x, _ in x >= 50 ? 7 : 0 }
        let s = try! XCTUnwrap(BodySilhouette.fromLabelMap(instanceLabel: 7, labelMap: map,
                                                           imageSize: CGSize(width: 200, height: 200)))
        XCTAssertTrue(s.contains(CGPoint(x: 150, y: 100)), "a point on the body hits")
        XCTAssertFalse(s.contains(CGPoint(x: 40, y: 100)), "a point off the body (left half) misses")
    }

    func test_firstHit_topmostBodyWinsAndFallsBackToFaceBox() {
        // Two candidates: A has a resolved silhouette (right half), B has only a face box (left area). The tap on
        // the right selects A by silhouette; a tap in B's face box (no silhouette) selects B by fallback.
        let map = labelMap(width: 100, height: 100) { x, _ in x >= 50 ? 1 : 0 }
        let sil = try! XCTUnwrap(BodySilhouette.fromLabelMap(instanceLabel: 1, labelMap: map,
                                                            imageSize: CGSize(width: 200, height: 200)))
        let a = UUID(), b = UUID()
        let candidates = [
            RemovableBodyHitTest.Candidate(id: a, silhouette: sil, faceRect: CGRect(x: 150, y: 90, width: 20, height: 20)),
            RemovableBodyHitTest.Candidate(id: b, silhouette: nil, faceRect: CGRect(x: 20, y: 90, width: 20, height: 20)),
        ]
        XCTAssertEqual(RemovableBodyHitTest.firstHit(imagePoint: CGPoint(x: 150, y: 100),
                                                     candidates: candidates, slop: 4), a)
        XCTAssertEqual(RemovableBodyHitTest.firstHit(imagePoint: CGPoint(x: 25, y: 95),
                                                     candidates: candidates, slop: 4), b,
                       "a face with no silhouette is still tappable by its face box")
        XCTAssertNil(RemovableBodyHitTest.firstHit(imagePoint: nil, candidates: candidates, slop: 4),
                     "a tap that missed the picture selects no one")
        XCTAssertNil(RemovableBodyHitTest.firstHit(imagePoint: CGPoint(x: 25, y: 5),
                                                   candidates: candidates, slop: 4),
                     "clear picture (no body, no face box) selects no one")
    }

    // MARK: outline geometry (change g)

    func test_boundarySegments_traceTheSilhouetteBoundary() {
        let map = labelMap(width: 20, height: 20) { x, y in (x >= 5 && x < 15 && y >= 5 && y < 15) ? 3 : 0 }
        let s = try! XCTUnwrap(BodySilhouette.fromLabelMap(instanceLabel: 3, labelMap: map,
                                                          imageSize: CGSize(width: 20, height: 20)))
        XCTAssertFalse(s.boundarySegments().isEmpty, "a filled silhouette has a traceable outline")
        XCTAssertFalse(s.fillRuns().isEmpty, "a filled silhouette has interior fill runs")
        // The fill runs stay within the silhouette's bounding box.
        for run in s.fillRuns() { XCTAssertTrue(s.bbox.insetBy(dx: -0.001, dy: -0.001).contains(run)) }
    }
}
