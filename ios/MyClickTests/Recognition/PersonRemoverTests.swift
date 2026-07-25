import XCTest
import CoreImage
import CoreGraphics
@testable import MyClick

final class PersonRemoverTests: XCTestCase {
    private let extent = CGRect(x: 0, y: 0, width: 200, height: 200)

    /// A white rectangle mask over `rect` on a black full-extent canvas — the shape a masker returns.
    private func whiteRect(_ rect: CGRect) -> CIImage {
        let white = CIImage(color: .white).cropped(to: rect)
        let black = CIImage(color: .black).cropped(to: extent)
        return white.composited(over: black).cropped(to: extent)
    }

    private struct FakeMasker: PersonRemovalMasking {
        var target: CIImage
        var keptUnion: CIImage?
        var targetMatched: Bool = true
        func masks(in image: CGImage, targetFaceRect: CGRect, keptFaceRects: [CGRect]) -> RemovalMasks? {
            RemovalMasks(target: target, keptUnion: keptUnion, targetMatched: targetMatched)
        }
    }
    private struct NilMasker: PersonRemovalMasking {
        func masks(in image: CGImage, targetFaceRect: CGRect, keptFaceRects: [CGRect]) -> RemovalMasks? { nil }
    }

    private var image: CGImage { TestBuffers.cgImage(side: 200) }
    private let faceRect = CGRect(x: 20, y: 20, width: 60, height: 60)

    func testSegmentationFailureRefuses() {
        let sut = PersonRemover(masker: NilMasker(), inpainter: StubInpainter())
        guard case .refused = sut.remove(targetFaceRect: faceRect, keptFaceRects: [], from: image) else {
            return XCTFail("expected refusal when segmentation returns nil")
        }
    }

    func testUnmatchedStrangerRefuses() {
        let masker = FakeMasker(target: whiteRect(faceRect), keptUnion: nil, targetMatched: false)
        let sut = PersonRemover(masker: masker, inpainter: StubInpainter())
        guard case .refused(let reason) = sut.remove(targetFaceRect: faceRect, keptFaceRects: [], from: image) else {
            return XCTFail("expected refusal when the stranger matched no instance")
        }
        XCTAssertTrue(reason.contains("find"))
    }

    func testEntangledRefuses() {
        // Kept subject overlaps the target heavily -> refuse ("too close to someone you're keeping").
        let masker = FakeMasker(target: whiteRect(CGRect(x: 20, y: 20, width: 60, height: 60)),
                                keptUnion: whiteRect(CGRect(x: 30, y: 30, width: 60, height: 60)))
        let sut = PersonRemover(masker: masker, inpainter: StubInpainter())
        guard case .refused(let reason) = sut.remove(targetFaceRect: faceRect, keptFaceRects: [], from: image) else {
            return XCTFail("expected refusal for an entangled removal")
        }
        XCTAssertTrue(reason.contains("close"))
    }

    func testCleanRemovalReturnsFullResImage() {
        // No kept union (nobody nearby) -> a clean removal via the stub inpainter.
        let masker = FakeMasker(target: whiteRect(faceRect), keptUnion: nil)
        let sut = PersonRemover(masker: masker, inpainter: StubInpainter())
        guard case .removed(let out) = sut.remove(targetFaceRect: faceRect, keptFaceRects: [], from: image) else {
            return XCTFail("expected a clean removal")
        }
        XCTAssertEqual(out.width, image.width)
        XCTAssertEqual(out.height, image.height)
    }

    func testDisjointKeptStillRemoves() {
        // A kept subject far from the target falls outside the working crop -> not entangled -> removes.
        let masker = FakeMasker(target: whiteRect(faceRect),
                                keptUnion: whiteRect(CGRect(x: 150, y: 150, width: 40, height: 40)))
        let sut = PersonRemover(masker: masker, inpainter: StubInpainter())
        guard case .removed = sut.remove(targetFaceRect: faceRect, keptFaceRects: [], from: image) else {
            return XCTFail("expected a clean removal when the kept subject is far away")
        }
    }

    func testNilInpainterRefuses() {
        let masker = FakeMasker(target: whiteRect(faceRect), keptUnion: nil)
        let sut = PersonRemover(masker: masker, inpainter: NoInpainter())
        guard case .refused(let reason) = sut.remove(targetFaceRect: faceRect, keptFaceRects: [], from: image) else {
            return XCTFail("expected refusal when no model is available")
        }
        XCTAssertTrue(reason.contains("available"))
    }

    // MARK: - the BRUSH-TRACED mask entry (person-removal v2) — a pre-built target mask, not a face box

    func testMaskEntryCleanRemoval() {
        // A whole-body target mask with nobody nearby -> a clean removal via the stub inpainter (the masker is
        // unused for the mask entry; a brush already traced the target).
        let sut = PersonRemover(masker: NilMasker(), inpainter: StubInpainter())
        guard case .removed(let out) = sut.remove(targetMask: whiteRect(faceRect), keptUnionMask: nil, from: image) else {
            return XCTFail("expected a clean removal via the mask entry")
        }
        XCTAssertEqual(out.width, image.width)
        XCTAssertEqual(out.height, image.height)
    }

    func testMaskEntryEntangledRefuses() {
        // A kept union heavily overlapping the traced target -> refuse (too close to someone you're keeping).
        let sut = PersonRemover(masker: NilMasker(), inpainter: StubInpainter())
        let target = whiteRect(CGRect(x: 20, y: 20, width: 60, height: 60))
        let kept = whiteRect(CGRect(x: 30, y: 30, width: 60, height: 60))
        guard case .refused(let reason) = sut.remove(targetMask: target, keptUnionMask: kept, from: image) else {
            return XCTFail("expected an entangled refusal via the mask entry")
        }
        XCTAssertTrue(reason.contains("close"))
    }

    func testMaskEntryNilInpainterRefuses() {
        let sut = PersonRemover(masker: NilMasker(), inpainter: NoInpainter())
        guard case .refused = sut.remove(targetMask: whiteRect(faceRect), keptUnionMask: nil, from: image) else {
            return XCTFail("expected refusal when no model is available")
        }
    }

    /// Crash-hardening (item 1): an EMPTY (all-black, no white) target mask has no bounding box, so the erase
    /// refuses cleanly rather than feeding a degenerate crop into the net. Fail-closed, never a crash.
    func testMaskEntryEmptyTargetRefuses() {
        let sut = PersonRemover(masker: NilMasker(), inpainter: StubInpainter())
        let allBlack = CIImage(color: .black).cropped(to: extent)
        guard case .refused = sut.remove(targetMask: allBlack, keptUnionMask: nil, from: image) else {
            return XCTFail("expected refusal for an empty target mask")
        }
    }

    // MARK: whole-body crop geometry (v2 change f) — the LaMa crop must cover the WHOLE BODY, not just the head

    func testCropCoversWholeBodyForTallSilhouette() {
        // A tall standing body bounding box (narrow + almost the full image height). The LaMa working crop is
        // built from THIS whole-body mask bbox, so it must span the full body height (squared up + expanded),
        // not collapse to a head-sized square.
        let body = CGRect(x: 400, y: 100, width: 120, height: 800)
        let crop = PersonRemover.squarishExpandedRect(body, imageWidth: 1000, imageHeight: 1000)
        // The crop covers the whole body vertically (top near the head, bottom near the feet).
        XCTAssertLessThanOrEqual(crop.minY, body.minY, "crop reaches the head")
        XCTAssertGreaterThanOrEqual(crop.maxY, body.maxY, "crop reaches the feet — the whole body, not the head")
        // Squared up: the shorter (width) axis grew to roughly match the body height, so the fill has context on
        // both sides of a narrow standing figure.
        XCTAssertGreaterThan(crop.width, body.width * 3, "the narrow body's crop is expanded toward square")
    }

    func testHeadOnlyBoxWouldGiveOnlyASmallCrop() {
        // A head-sized bbox (what the OLD face-region path would feed) yields a SMALL crop — the contrast that
        // shows a whole-body mask (above) is what makes the erase cover the body.
        let head = CGRect(x: 440, y: 100, width: 90, height: 90)
        let crop = PersonRemover.squarishExpandedRect(head, imageWidth: 1000, imageHeight: 1000)
        XCTAssertLessThan(crop.height, 250, "a head-sized bbox can never cover a standing body")
    }
}
