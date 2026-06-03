// MyClickTests/HeadFallbackTests.swift
import XCTest
import CoreGraphics
@testable import MyClick

final class HeadFallbackTests: XCTestCase {

    // MARK: - headRegion(forBody:)

    func test_headRegion_isTopAnchored() {
        let body = CGRect(x: 100, y: 200, width: 80, height: 240)
        let head = HeadFallback.headRegion(forBody: body)
        XCTAssertEqual(head.minY, body.minY, accuracy: 1e-9, "head sits at the top of the body")
        XCTAssertLessThan(head.maxY, body.maxY, "head must not reach the body's bottom")
    }

    func test_headRegion_isNarrowerThanBody_andHorizontallyCentred() {
        let body = CGRect(x: 100, y: 200, width: 80, height: 240)
        let head = HeadFallback.headRegion(forBody: body)
        XCTAssertLessThan(head.width, body.width, "a head is narrower than the shoulders/torso")
        XCTAssertEqual(head.midX, body.midX, accuracy: 1e-9, "head is horizontally centred on the body")
    }

    func test_headRegion_isFullyInsideBody() {
        let body = CGRect(x: 100, y: 200, width: 80, height: 240)
        let head = HeadFallback.headRegion(forBody: body)
        XCTAssertTrue(body.contains(head), "head region must be fully inside the body box")
    }

    func test_headRegion_usesConfiguredFractions() {
        let body = CGRect(x: 0, y: 0, width: 100, height: 1000)
        let head = HeadFallback.headRegion(forBody: body)
        XCTAssertEqual(head.height, 1000 * HeadFallback.headHeightFraction, accuracy: 1e-9)
        XCTAssertEqual(head.width, 100 * HeadFallback.headWidthFraction, accuracy: 1e-9)
    }

    // MARK: - headFallbackBoxes(bodyRects:faceRects:)

    func test_fallback_bodyWithNoFace_yieldsAHeadBox() {
        let body = CGRect(x: 100, y: 200, width: 80, height: 240)
        let boxes = HeadFallback.headFallbackBoxes(bodyRects: [body], faceRects: [])
        XCTAssertEqual(boxes.count, 1, "a body with no detected face must get a head fallback box")
        XCTAssertEqual(boxes.first, HeadFallback.headRegion(forBody: body))
    }

    func test_fallback_bodyWhoseFaceWasFound_yieldsNothing() {
        let body = CGRect(x: 100, y: 200, width: 80, height: 240)
        let face = HeadFallback.headRegion(forBody: body)   // a face right where the head is
        let boxes = HeadFallback.headFallbackBoxes(bodyRects: [body], faceRects: [face])
        XCTAssertTrue(boxes.isEmpty, "a body whose face was already detected must not get a redundant blur")
    }

    func test_fallback_smallFaceInsideHeadRegion_suppressesViaIoMin() {
        // A small detected face fully inside the (larger) head region: low IoU but high IoMin.
        // The body must still be treated as "face found" so we do not double-blur it.
        let body = CGRect(x: 100, y: 200, width: 200, height: 600)
        let head = HeadFallback.headRegion(forBody: body)
        let smallFace = CGRect(x: head.midX - 10, y: head.minY + 10, width: 20, height: 20)
        let boxes = HeadFallback.headFallbackBoxes(bodyRects: [body], faceRects: [smallFace])
        XCTAssertTrue(boxes.isEmpty, "a small face inside the head region should suppress the fallback (IoMin)")
    }

    func test_fallback_faceElsewhere_doesNotSuppress() {
        let body = CGRect(x: 100, y: 200, width: 80, height: 240)
        let unrelatedFace = CGRect(x: 900, y: 900, width: 30, height: 30)
        let boxes = HeadFallback.headFallbackBoxes(bodyRects: [body], faceRects: [unrelatedFace])
        XCTAssertEqual(boxes.count, 1, "a face far from this body must not suppress its head fallback")
    }

    func test_fallback_multipleBodies_mixedCoverage() {
        let covered = CGRect(x: 0, y: 0, width: 80, height: 240)
        let uncovered = CGRect(x: 500, y: 0, width: 80, height: 240)
        let faceForCovered = HeadFallback.headRegion(forBody: covered)
        let boxes = HeadFallback.headFallbackBoxes(bodyRects: [covered, uncovered],
                                                   faceRects: [faceForCovered])
        XCTAssertEqual(boxes, [HeadFallback.headRegion(forBody: uncovered)],
                       "only the body without a face yields a head box")
    }

    func test_fallback_emptyBodies_yieldsNothing() {
        XCTAssertTrue(HeadFallback.headFallbackBoxes(bodyRects: [], faceRects: []).isEmpty)
    }
}
