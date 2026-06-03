// MyClickTests/ManualFaceCaptureTests.swift
import XCTest
import CoreGraphics
@testable import MyClick
import RecognitionKit

final class ManualFaceCaptureTests: XCTestCase {

    // A 1x1 transparent image is enough — detectors are faked, only geometry/tier-selection is tested.
    private func image(_ w: Int = 1000, _ h: Int = 800) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    // MARK: - cropRegion (pure)

    func test_cropRegion_isCentredOnTap_atDefaultFraction() {
        let size = CGSize(width: 1000, height: 800)   // min dimension 800
        let crop = ManualFaceCapture.cropRegion(around: CGPoint(x: 500, y: 400), imageSize: size, fraction: 0.25)
        // side = 800 * 0.25 = 200; centred on (500,400) -> origin (400, 300)
        XCTAssertEqual(crop.width, 200, accuracy: 1e-9)
        XCTAssertEqual(crop.height, 200, accuracy: 1e-9)
        XCTAssertEqual(crop.midX, 500, accuracy: 1e-9)
        XCTAssertEqual(crop.midY, 400, accuracy: 1e-9)
    }

    func test_cropRegion_clampsAtTopLeftEdge() {
        let size = CGSize(width: 1000, height: 800)
        let crop = ManualFaceCapture.cropRegion(around: CGPoint(x: 10, y: 10), imageSize: size, fraction: 0.25)
        XCTAssertGreaterThanOrEqual(crop.minX, 0)
        XCTAssertGreaterThanOrEqual(crop.minY, 0)
        XCTAssertEqual(crop.minX, 0, accuracy: 1e-9)   // clamped to the left edge
        XCTAssertEqual(crop.minY, 0, accuracy: 1e-9)
        XCTAssertEqual(crop.width, 200, accuracy: 1e-9)   // size preserved, just shifted in-bounds
    }

    func test_cropRegion_clampsAtBottomRightEdge() {
        let size = CGSize(width: 1000, height: 800)
        let crop = ManualFaceCapture.cropRegion(around: CGPoint(x: 995, y: 795), imageSize: size, fraction: 0.25)
        XCTAssertLessThanOrEqual(crop.maxX, 1000)
        XCTAssertLessThanOrEqual(crop.maxY, 800)
        XCTAssertEqual(crop.maxX, 1000, accuracy: 1e-9)
        XCTAssertEqual(crop.maxY, 800, accuracy: 1e-9)
    }

    func test_cropRegion_clampsSizeWhenImageSmallerThanCrop() {
        let size = CGSize(width: 100, height: 80)
        // fraction 0.25 of min(100,80)=80 -> side 20, fits; force an oversize fraction.
        let crop = ManualFaceCapture.cropRegion(around: CGPoint(x: 50, y: 40), imageSize: size, fraction: 4.0)
        XCTAssertEqual(crop.width, 80, accuracy: 1e-9)    // side clamped to min dimension
        XCTAssertEqual(crop.height, 80, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(crop.minX, 0)
        XCTAssertLessThanOrEqual(crop.maxX, 100)
    }

    // MARK: - mapBoxBack (pure)

    func test_mapBoxBack_addsCropOrigin() {
        let cropOrigin = CGPoint(x: 400, y: 300)
        let boxInCrop = CGRect(x: 10, y: 20, width: 50, height: 60)
        let mapped = ManualFaceCapture.mapBoxBack(boxInCrop, cropOrigin: cropOrigin)
        XCTAssertEqual(mapped, CGRect(x: 410, y: 320, width: 50, height: 60))
    }

    // MARK: - tier chain (with fakes)

    private struct FakeFaceDetector: FaceDetecting {
        var boxes: [FaceBox]
        func detectFaces(in image: CGImage) throws -> [FaceBox] { boxes }
    }
    private struct ThrowingFaceDetector: FaceDetecting {
        func detectFaces(in image: CGImage) throws -> [FaceBox] { throw NSError(domain: "test", code: 1) }
    }
    private struct FakeBodyDetector: HumanBodyDetecting {
        var bodies: [CGRect]
        func detectBodies(in image: CGImage) -> [CGRect] { bodies }
    }

    func test_tier1_detectFaceInCrop_mapsBackToImageCoords() {
        // The crop runs at a tap; a face found at a crop-local box maps back to image coords.
        let tap = CGPoint(x: 500, y: 400)
        let img = image()
        let crop = ManualFaceCapture.cropRegion(around: tap, imageSize: CGSize(width: 1000, height: 800),
                                                fraction: ManualFaceCapture.defaultCropFraction)
        // Place the fake face at the crop's centre (in crop-local coords).
        let localBox = CGRect(x: crop.width / 2 - 20, y: crop.height / 2 - 20, width: 40, height: 40)
        let svc = ManualFaceCapture(faceDetector: FakeFaceDetector(boxes: [FaceBox(rect: localBox)]),
                                    bodyDetector: FakeBodyDetector(bodies: []))
        let face = svc.face(atImagePoint: tap, in: img)
        XCTAssertEqual(face.source, .manual)
        XCTAssertTrue(face.isHidden)
        XCTAssertFalse(face.isMatch)
        // Mapped box centre should be ~ the tap (crop centre maps to tap).
        XCTAssertEqual(face.rect.midX, tap.x, accuracy: 1.0)
        XCTAssertEqual(face.rect.midY, tap.y, accuracy: 1.0)
    }

    func test_tier1_skipsFaceFarFromTap_thenFallsThrough() {
        // A detected face nowhere near the tap is ignored; with no body, we land on the ellipse.
        let tap = CGPoint(x: 500, y: 400)
        let farLocalBox = CGRect(x: 0, y: 0, width: 5, height: 5)   // crop corner, far from centre/tap
        let svc = ManualFaceCapture(faceDetector: FakeFaceDetector(boxes: [FaceBox(rect: farLocalBox)]),
                                    bodyDetector: FakeBodyDetector(bodies: []))
        let face = svc.face(atImagePoint: tap, in: image())
        XCTAssertEqual(face.shape, .ellipse)   // fell through to tier 3
    }

    func test_tier2_bodyHeadContainingTap_yieldsHeadRegion() {
        let tap = CGPoint(x: 500, y: 400)
        // A body whose head region (top 28% of the box) contains the tap.
        let body = CGRect(x: 400, y: 360, width: 200, height: 300)   // head region ~ y 360..444, x 440..560
        XCTAssertTrue(HeadFallback.headRegion(forBody: body).contains(tap))
        let svc = ManualFaceCapture(faceDetector: FakeFaceDetector(boxes: []),
                                    bodyDetector: FakeBodyDetector(bodies: [body]))
        let face = svc.face(atImagePoint: tap, in: image())
        XCTAssertEqual(face.rect, HeadFallback.headRegion(forBody: body))
        XCTAssertEqual(face.source, .manual)
    }

    func test_tier3_nothingDetected_dropsDefaultEllipseOnTap() {
        let tap = CGPoint(x: 500, y: 400)
        let svc = ManualFaceCapture(faceDetector: FakeFaceDetector(boxes: []),
                                    bodyDetector: FakeBodyDetector(bodies: []))
        let face = svc.face(atImagePoint: tap, in: image())
        XCTAssertEqual(face.shape, .ellipse)
        XCTAssertEqual(face.source, .manual)
        XCTAssertEqual(face.rect.midX, tap.x, accuracy: 1e-9)
        XCTAssertEqual(face.rect.midY, tap.y, accuracy: 1e-9)
        XCTAssertGreaterThan(face.rect.width, 0)
    }

    func test_faceDetectorThrows_failsClosedToLowerTier() {
        // A throwing detector (tier 1 "cannot decide") must not crash — fall through to ellipse.
        let tap = CGPoint(x: 500, y: 400)
        let svc = ManualFaceCapture(faceDetector: ThrowingFaceDetector(),
                                    bodyDetector: FakeBodyDetector(bodies: []))
        let face = svc.face(atImagePoint: tap, in: image())
        XCTAssertEqual(face.shape, .ellipse)
        XCTAssertEqual(face.source, .manual)
    }

    func test_ellipseIsClampedIntoImageBounds() {
        // A tap at the very edge still yields an in-bounds ellipse rect.
        let svc = ManualFaceCapture(faceDetector: FakeFaceDetector(boxes: []),
                                    bodyDetector: FakeBodyDetector(bodies: []))
        let face = svc.face(atImagePoint: CGPoint(x: 2, y: 2), in: image(1000, 800))
        XCTAssertGreaterThanOrEqual(face.rect.minX, 0)
        XCTAssertGreaterThanOrEqual(face.rect.minY, 0)
        XCTAssertLessThanOrEqual(face.rect.maxX, 1000)
        XCTAssertLessThanOrEqual(face.rect.maxY, 800)
    }
}
