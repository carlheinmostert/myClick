import XCTest
import CoreGraphics
@testable import RecognitionKit

final class BoxMergingTests: XCTestCase {
    func test_iou_ofIdenticalRects_isOne() {
        let r = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertEqual(BoxMerging.iou(r, r), 1.0, accuracy: 1e-9)
    }
    func test_iou_ofDisjointRects_isZero() {
        XCTAssertEqual(BoxMerging.iou(CGRect(x: 0, y: 0, width: 10, height: 10),
                                      CGRect(x: 100, y: 100, width: 10, height: 10)), 0)
    }
    func test_nms_collapsesOverlappingToTheLarger() {
        let big = FaceBox(rect: CGRect(x: 0, y: 0, width: 20, height: 20))
        let small = FaceBox(rect: CGRect(x: 1, y: 1, width: 18, height: 18))   // heavily overlaps big
        let result = BoxMerging.nonMaxSuppress([small, big], iouThreshold: 0.4)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.rect, big.rect)
    }
    func test_nms_keepsDisjointBoxes() {
        let a = FaceBox(rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        let b = FaceBox(rect: CGRect(x: 100, y: 100, width: 10, height: 10))
        XCTAssertEqual(BoxMerging.nonMaxSuppress([a, b]).count, 2)
    }
    func test_nms_suppressesContainedBox_evenWithLowIoU() {
        // A small "eyes" box fully inside the full-face box: IoU is tiny, but it's a sub-region of
        // the same face, so containment (IoMin) suppression must drop it and keep the full box.
        let face = FaceBox(rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        let eyes = FaceBox(rect: CGRect(x: 40, y: 45, width: 20, height: 12))
        XCTAssertLessThan(BoxMerging.iou(face.rect, eyes.rect), 0.4)   // IoU alone would NOT merge
        let result = BoxMerging.nonMaxSuppress([face, eyes])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.rect, face.rect)
    }

    func test_nonMaxSuppress_salvagesEyesFromSuppressedOntoEyelessKept() {
        // The still path's recall passes (tiled/rotation) can produce a LARGER box WITHOUT eye
        // landmarks for the same face that a smaller full-image detection carries WITH eyes. NMS
        // keeps the larger (eyeless) box, which would force FaceAlignment into an unaligned crop.
        // The kept box must adopt the suppressed box's eyes so alignment still works (Refs #98).
        let large = FaceBox(rect: CGRect(x: 0, y: 0, width: 40, height: 40))   // no eyes, larger
        let small = FaceBox(rect: CGRect(x: 2, y: 2, width: 36, height: 36),   // overlaps large
                            leftEye: CGPoint(x: 10, y: 10),
                            rightEye: CGPoint(x: 30, y: 10))
        let result = BoxMerging.nonMaxSuppress([small, large], iouThreshold: 0.4)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.rect, large.rect)
        XCTAssertEqual(result.first?.leftEye, CGPoint(x: 10, y: 10))
        XCTAssertEqual(result.first?.rightEye, CGPoint(x: 30, y: 10))
    }

    func test_nonMaxSuppress_doesNotOverwriteExistingEyesOnKept() {
        // When the kept (larger) box already HAS eyes, a smaller overlapping box's eyes must not
        // clobber them — the larger detection's own landmarks win.
        let large = FaceBox(rect: CGRect(x: 0, y: 0, width: 40, height: 40),
                            leftEye: CGPoint(x: 11, y: 11),
                            rightEye: CGPoint(x: 31, y: 11))
        let small = FaceBox(rect: CGRect(x: 2, y: 2, width: 36, height: 36),
                            leftEye: CGPoint(x: 99, y: 99),
                            rightEye: CGPoint(x: 88, y: 99))
        let result = BoxMerging.nonMaxSuppress([small, large], iouThreshold: 0.4)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.leftEye, CGPoint(x: 11, y: 11))
        XCTAssertEqual(result.first?.rightEye, CGPoint(x: 31, y: 11))
    }

    func test_nonMaxSuppress_nonOverlappingEyedBoxesBothKept() {
        // Two distinct faces (non-overlapping), each with its own eyes: both kept, each retains
        // its own landmarks — no cross-contamination between separate faces.
        let a = FaceBox(rect: CGRect(x: 0, y: 0, width: 10, height: 10),
                        leftEye: CGPoint(x: 2, y: 3), rightEye: CGPoint(x: 7, y: 3))
        let b = FaceBox(rect: CGRect(x: 100, y: 100, width: 10, height: 10),
                        leftEye: CGPoint(x: 102, y: 103), rightEye: CGPoint(x: 107, y: 103))
        let result = BoxMerging.nonMaxSuppress([a, b])
        XCTAssertEqual(result.count, 2)
        let byX = result.sorted { $0.rect.minX < $1.rect.minX }
        XCTAssertEqual(byX.first?.leftEye, CGPoint(x: 2, y: 3))
        XCTAssertEqual(byX.first?.rightEye, CGPoint(x: 7, y: 3))
        XCTAssertEqual(byX.last?.leftEye, CGPoint(x: 102, y: 103))
        XCTAssertEqual(byX.last?.rightEye, CGPoint(x: 107, y: 103))
    }
}
