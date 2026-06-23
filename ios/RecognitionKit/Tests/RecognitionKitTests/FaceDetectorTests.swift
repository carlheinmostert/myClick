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

    func test_iou_identicalIsOne_disjointIsZero() {
        XCTAssertEqual(FaceDetector.iou(leftBox, leftBox), 1, accuracy: 1e-6)
        XCTAssertEqual(FaceDetector.iou(leftBox, rightBox), 0, accuracy: 1e-6)
    }
}
