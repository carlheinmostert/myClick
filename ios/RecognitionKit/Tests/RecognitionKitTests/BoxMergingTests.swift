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

    func test_bestEyeDonor_rejectsAWrongFaceDonorThatMerelyOverlaps() {
        // The CORE of the IMG_1844 cross. An eyeless kept box for face A needs eyes salvaged onto it.
        // Two eye-carrying detections OVERLAP that kept box: face A's own (eyes inside the kept rect)
        // and face B's neighbour (eyes OUTSIDE the kept rect, but the rects overlap ~0.6-0.98). The
        // old overlap-first-match could graft face B's eyes; the fix must pick face A's, because only
        // its eyes lie inside the kept box's rect.
        let keptA = FaceBox(rect: CGRect(x: 0, y: 0, width: 100, height: 100))   // eyeless
        let ownDonor = FaceBox(rect: CGRect(x: 2, y: 2, width: 96, height: 96),
                               leftEye: CGPoint(x: 25, y: 40), rightEye: CGPoint(x: 70, y: 40))   // eyes in keptA
        let wrongDonor = FaceBox(rect: CGRect(x: 40, y: 0, width: 100, height: 100),              // overlaps keptA
                                 leftEye: CGPoint(x: 110, y: 40), rightEye: CGPoint(x: 130, y: 40)) // eyes OUTSIDE keptA

        // Both donors overlap the kept box (the precondition that made the wrong one eligible).
        XCTAssertGreaterThan(BoxMerging.iou(keptA.rect, ownDonor.rect), 0.4)
        XCTAssertGreaterThanOrEqual(BoxMerging.ioMin(keptA.rect, wrongDonor.rect), 0.6)

        // Order must not matter: try the wrong donor first AND the own donor first.
        for candidates in [[wrongDonor, ownDonor], [ownDonor, wrongDonor]] {
            let donor = BoxMerging.bestEyeDonor(for: keptA, among: candidates)
            XCTAssertEqual(donor?.leftEye, ownDonor.leftEye, "picked the WRONG face's eyes")
            XCTAssertEqual(donor?.rightEye, ownDonor.rightEye, "picked the WRONG face's eyes")
        }
    }

    func test_bestEyeDonor_skipsSalvageWhenNoDonorEyesAreInsideTheKeptBox() {
        // Fail-closed: if the only overlapping eye-carrier's eyes fall OUTSIDE the kept box (it's the
        // neighbour, not this face), salvage is SKIPPED — better an unaligned square-margin crop (a
        // likely "stranger", the safe direction) than another face's eyes grafted on.
        let keptA = FaceBox(rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        let wrongDonor = FaceBox(rect: CGRect(x: 40, y: 0, width: 100, height: 100),
                                 leftEye: CGPoint(x: 110, y: 40), rightEye: CGPoint(x: 130, y: 40))
        XCTAssertNil(BoxMerging.bestEyeDonor(for: keptA, among: [wrongDonor]))
    }

    func test_nonMaxSuppress_doesNotCrossEyesBetweenTwoFaces_acrossShuffles() {
        // Integration-level reproduction of the IMG_1844 cross at the public NMS boundary. Two faces,
        // each with its own eye-carrying detection plus several EYELESS recall boxes (tiled/rotation/
        // secondary passes strip landmarks). The kept (largest) box per face is eyeless and must adopt
        // ITS OWN face's eyes — never the neighbour's. The bug was order/timing dependent, so assert
        // across many input shuffles.
        let faceA_eyes = (left: CGPoint(x: 25, y: 40), right: CGPoint(x: 75, y: 40))
        let faceB_eyes = (left: CGPoint(x: 165, y: 40), right: CGPoint(x: 215, y: 40))
        let detA = FaceBox(rect: CGRect(x: 0, y: 0, width: 100, height: 100),
                           leftEye: faceA_eyes.left, rightEye: faceA_eyes.right)
        let detB = FaceBox(rect: CGRect(x: 140, y: 0, width: 100, height: 100),
                           leftEye: faceB_eyes.left, rightEye: faceB_eyes.right)
        // Eyeless recall boxes, slightly larger than each detection so each becomes the kept box.
        let recallA = [FaceBox(rect: CGRect(x: -3, y: -3, width: 106, height: 106)),
                       FaceBox(rect: CGRect(x: -2, y: -1, width: 104, height: 103))]
        let recallB = [FaceBox(rect: CGRect(x: 137, y: -3, width: 106, height: 106)),
                       FaceBox(rect: CGRect(x: 138, y: -1, width: 104, height: 103))]
        let candidates = [detA, detB] + recallA + recallB

        for shuffle in 0..<200 {
            var ordered = candidates
            ordered.shuffle()
            let result = BoxMerging.nonMaxSuppress(ordered, iouThreshold: 0.4)
            XCTAssertEqual(result.count, 2, "shuffle \(shuffle): expected 2 merged faces")
            for box in result {
                guard let le = box.leftEye, let re = box.rightEye else {
                    XCTFail("shuffle \(shuffle): a merged box lost its eyes"); continue
                }
                let mid = CGPoint(x: (le.x + re.x) / 2, y: (le.y + re.y) / 2)
                XCTAssertTrue(box.rect.contains(mid),
                              "shuffle \(shuffle): box \(box.rect) holds eyes \(mid) from the OTHER face")
                if box.rect.midX < 120 {   // face A side
                    XCTAssertEqual(box.leftEye, faceA_eyes.left, "shuffle \(shuffle): face A crossed")
                    XCTAssertEqual(box.rightEye, faceA_eyes.right, "shuffle \(shuffle): face A crossed")
                } else {                   // face B side
                    XCTAssertEqual(box.leftEye, faceB_eyes.left, "shuffle \(shuffle): face B crossed")
                    XCTAssertEqual(box.rightEye, faceB_eyes.right, "shuffle \(shuffle): face B crossed")
                }
            }
        }
    }

    func test_nonMaxSuppress_isDeterministicAcrossInputOrder() {
        // The stable area-then-(minX,minY) tiebreaker means identical inputs always merge identically,
        // regardless of input order — removing the run-to-run nondeterminism that masked the cross.
        let detA = FaceBox(rect: CGRect(x: 0, y: 0, width: 100, height: 100),
                           leftEye: CGPoint(x: 25, y: 40), rightEye: CGPoint(x: 75, y: 40))
        let detB = FaceBox(rect: CGRect(x: 120, y: 0, width: 100, height: 100),
                           leftEye: CGPoint(x: 145, y: 40), rightEye: CGPoint(x: 195, y: 40))
        let recallA = FaceBox(rect: CGRect(x: -2, y: -2, width: 104, height: 104))
        let recallB = FaceBox(rect: CGRect(x: 118, y: -2, width: 104, height: 104))
        let candidates = [detA, detB, recallA, recallB]

        let reference = BoxMerging.nonMaxSuppress(candidates, iouThreshold: 0.4)
            .sorted { $0.rect.minX < $1.rect.minX }
        for shuffle in 0..<100 {
            var ordered = candidates
            ordered.shuffle()
            let result = BoxMerging.nonMaxSuppress(ordered, iouThreshold: 0.4)
                .sorted { $0.rect.minX < $1.rect.minX }
            XCTAssertEqual(result, reference, "shuffle \(shuffle): merge result depends on input order")
        }
    }
}
