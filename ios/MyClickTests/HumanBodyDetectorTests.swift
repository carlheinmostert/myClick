// MyClickTests/HumanBodyDetectorTests.swift
import XCTest
import CoreGraphics
@testable import MyClick

/// Unit-tests the Vision normalised (bottom-left, [0,1]) -> pixel (top-left) conversion in isolation.
/// This y-flip is the likely bug source called out in the spec, so it is verified without hardware.
final class HumanBodyDetectorTests: XCTestCase {

    func test_fullFrameBox_mapsToFullImage() {
        let bb = CGRect(x: 0, y: 0, width: 1, height: 1)
        let out = HumanBodyDetector.pixelRect(fromNormalized: bb, imageWidth: 400, imageHeight: 300)
        XCTAssertEqual(out, CGRect(x: 0, y: 0, width: 400, height: 300))
    }

    func test_topLeftQuadrant_inVisionSpace_mapsToTopLeftPixels() {
        // Vision origin is BOTTOM-LEFT. A box in the TOP-LEFT of the image has small x and HIGH y
        // (its top edge maxY is near 1). It must map to small pixel x and small pixel y (top-left).
        let bb = CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)   // top-left half in Vision space
        let out = HumanBodyDetector.pixelRect(fromNormalized: bb, imageWidth: 400, imageHeight: 300)
        XCTAssertEqual(out, CGRect(x: 0, y: 0, width: 200, height: 150),
                       "top-left in Vision (high y) must become top-left in pixels (y=0)")
    }

    func test_bottomLeftQuadrant_inVisionSpace_mapsToBottomPixels() {
        // A box at the BOTTOM-LEFT in Vision space (low y) must map to the bottom in pixel space.
        let bb = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let out = HumanBodyDetector.pixelRect(fromNormalized: bb, imageWidth: 400, imageHeight: 300)
        XCTAssertEqual(out, CGRect(x: 0, y: 150, width: 200, height: 150),
                       "bottom in Vision (low y) must become bottom in pixels (y=150)")
    }

    func test_yFlip_isAroundImageCentre() {
        // A 0.2-tall box whose top edge is at maxY=0.8: top-left pixel y = (1-0.8)*h.
        let bb = CGRect(x: 0.25, y: 0.6, width: 0.5, height: 0.2)   // maxY = 0.8
        let out = HumanBodyDetector.pixelRect(fromNormalized: bb, imageWidth: 1000, imageHeight: 1000)
        XCTAssertEqual(out.minX, 250, accuracy: 1e-9)
        XCTAssertEqual(out.minY, 200, accuracy: 1e-9, "(1 - maxY) * h = (1 - 0.8) * 1000")
        XCTAssertEqual(out.width, 500, accuracy: 1e-9)
        XCTAssertEqual(out.height, 200, accuracy: 1e-9)
    }
}
