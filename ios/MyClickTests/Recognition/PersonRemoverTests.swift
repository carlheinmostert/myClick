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
}
