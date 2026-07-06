import XCTest
import CoreImage
import CoreGraphics
@testable import RecognitionKit

final class FaceDetectorTests: XCTestCase {
    // `loadFixture` lives in TestHelpers.swift, shared across the suite (Refs #187).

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

    // MARK: - Landmark-to-pose pairing (regression: IMG_1844 live/still identity swap)
    //
    // The live path detects faces in two passes (rectangles for the box/pose, then landmarks for the
    // eyes) and used to zip them BY INDEX. Vision does not guarantee the landmarks pass preserves
    // `inputFaceObservations` order, so on some images (bench case 5 / IMG_1844) the two faces' eyes
    // came back swapped — the left box got the right face's eyes, the eye-aligned crop landed on the
    // wrong face, and the live path tagged the left box with the right face's identity. Pairing by
    // bounding-box overlap removes the order assumption. These tests fix that pairing in place.

    private let leftBox = CGRect(x: 0.10, y: 0.50, width: 0.15, height: 0.20)
    private let rightBox = CGRect(x: 0.70, y: 0.50, width: 0.15, height: 0.20)

    func test_pairsByOverlap_whenLandmarksReturnedSwapped() {
        // pose order [left, right]; landmarks returned in the OPPOSITE order [right, left].
        let pairing = FaceDetector.pairLandmarksToPoses(poseBoxes: [leftBox, rightBox],
                                                        landmarkBoxes: [rightBox, leftBox])
        // pose0 (left) must pick landmark index 1 (the left landmark), pose1 (right) -> index 0.
        XCTAssertEqual(pairing, [1, 0], "geometric pairing must follow overlap, not list index")
    }

    func test_pairsInOrder_whenAligned() {
        let pairing = FaceDetector.pairLandmarksToPoses(poseBoxes: [leftBox, rightBox],
                                                        landmarkBoxes: [leftBox, rightBox])
        XCTAssertEqual(pairing, [0, 1], "in-order input must be unchanged")
    }

    func test_pairsNil_whenNoLandmarkOverlaps() {
        let disjoint = CGRect(x: 0.70, y: 0.00, width: 0.05, height: 0.05)
        let pairing = FaceDetector.pairLandmarksToPoses(poseBoxes: [leftBox],
                                                        landmarkBoxes: [disjoint])
        XCTAssertEqual(pairing, [nil], "no overlap -> nil so FaceAlignment uses the square-margin fallback")
    }

    // MARK: - pairLandmarksToPoses regression coverage (Refs #563)
    //
    // The pairing method fixed the IMG_1844 eye-swap regression but shipped with zero direct tests;
    // these lock its contract in place — trivial cases, empty inputs, the higher-IoU winner, and the
    // one-to-one exclusivity that #612 added.

    func test_pairsSingleFaceToSingleLandmark() {
        let pairing = FaceDetector.pairLandmarksToPoses(poseBoxes: [leftBox], landmarkBoxes: [leftBox])
        XCTAssertEqual(pairing, [0], "single face pairs to the single landmark observation")
    }

    func test_pairsEmpty_whenNoObservations() {
        XCTAssertEqual(FaceDetector.pairLandmarksToPoses(poseBoxes: [], landmarkBoxes: []), [])
    }

    func test_poseWithoutAnyLandmarks_pairsNil() {
        let pairing = FaceDetector.pairLandmarksToPoses(poseBoxes: [leftBox, rightBox], landmarkBoxes: [])
        XCTAssertEqual(pairing, [nil, nil], "no landmark boxes at all -> every pose falls back")
    }

    func test_higherIoULandmarkWins_whenOnePartiallyOverlapsTwoBoxes() {
        // A landmark box sitting mostly over `leftBox` but clipping into `rightBox`: leftBox must win
        // on IoU. A second landmark exactly on rightBox lets both poses pair without contention.
        let mostlyLeft = CGRect(x: 0.11, y: 0.50, width: 0.15, height: 0.20) // near-identical to leftBox
        let pairing = FaceDetector.pairLandmarksToPoses(poseBoxes: [leftBox, rightBox],
                                                        landmarkBoxes: [mostlyLeft, rightBox])
        XCTAssertEqual(pairing, [0, 1], "each pose takes its higher-IoU landmark")
    }

    // #612: two siblings whose pose boxes both overlap the SAME landmark observation most must NOT
    // both pair to it. Without one-to-one exclusivity the second child inherits the first child's eye
    // points, the aligned crop lands on the wrong eyes, the embedding craters, and an enrolled child is
    // obscured as a stranger. Greedy-exclusive gives the first pose the shared landmark and the second
    // pose its next-best (here nil, so FaceAlignment uses the square-margin fallback rather than the
    // WRONG eyes).
    func test_twoPosesDoNotShareOneLandmark() {
        // Two overlapping sibling pose boxes; only ONE landmark observation, overlapping both.
        let siblingA = CGRect(x: 0.30, y: 0.50, width: 0.20, height: 0.20)
        let siblingB = CGRect(x: 0.38, y: 0.50, width: 0.20, height: 0.20) // overlaps A
        let sharedLandmark = CGRect(x: 0.31, y: 0.50, width: 0.20, height: 0.20) // best IoU with A
        let pairing = FaceDetector.pairLandmarksToPoses(poseBoxes: [siblingA, siblingB],
                                                        landmarkBoxes: [sharedLandmark])
        XCTAssertEqual(pairing[0], 0, "the higher-IoU pose consumes the shared landmark")
        XCTAssertNil(pairing[1], "the second pose must NOT reuse the consumed landmark (#612)")
        XCTAssertEqual(pairing.compactMap { $0 }.count, Set(pairing.compactMap { $0 }).count,
                       "no landmark index is assigned to two poses")
    }
}
