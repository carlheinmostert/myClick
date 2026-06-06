// MyClickTests/ScrollTransformTests.swift
import XCTest
import CoreGraphics
@testable import MyClick

/// The pure image<->card coordinate mapping the UIScrollView-backed review surface publishes (build
/// 42). The scroll view hands SwiftUI an `imageFrameInCard` (the drawn image's rect in card space) and
/// the image's pixel size; the overlay maps image-px markers into card space through `cardRect`, and a
/// tap on the overlay back to image-px through `imagePoint` / `imageRect`. These mirror the gesture
/// pipeline (place a marker, reverse-detect a tap, write back a dragged ellipse) without a running view.
final class ScrollTransformTests: XCTestCase {

    // MARK: aspectFitRect — the fit (zoom == 1) drawn-image rect the scroll reproduces

    func test_aspectFitRect_portraitInSquare_letterboxesHorizontally() {
        // 100x200 image in a 100x100 card -> scale 0.5, drawn 50x100, centred -> x-offset 25, y 0.
        let r = aspectFitRect(imageSize: CGSize(width: 100, height: 200), in: CGSize(width: 100, height: 100))
        XCTAssertEqual(r.minX, 25, accuracy: 0.001)
        XCTAssertEqual(r.minY, 0, accuracy: 0.001)
        XCTAssertEqual(r.width, 50, accuracy: 0.001)
        XCTAssertEqual(r.height, 100, accuracy: 0.001)
    }

    func test_aspectFitRect_wideInSquare_pillarboxesVertically() {
        // 200x100 image in 100x100 -> scale 0.5, drawn 100x50, centred -> y-offset 25.
        let r = aspectFitRect(imageSize: CGSize(width: 200, height: 100), in: CGSize(width: 100, height: 100))
        XCTAssertEqual(r.minX, 0, accuracy: 0.001)
        XCTAssertEqual(r.minY, 25, accuracy: 0.001)
        XCTAssertEqual(r.width, 100, accuracy: 0.001)
        XCTAssertEqual(r.height, 50, accuracy: 0.001)
    }

    func test_aspectFitRect_degenerateImage_returnsZero() {
        XCTAssertEqual(aspectFitRect(imageSize: .zero, in: CGSize(width: 100, height: 100)), .zero)
    }

    // MARK: cardRect — image-px rect -> card-space rect, at fit and zoomed

    func test_cardRect_atFit_mapsThroughLetterbox() {
        // Fit transform for a 100x200 image in a 100x100 card.
        let t = ScrollTransform.fitted(imageSize: CGSize(width: 100, height: 200),
                                       in: CGSize(width: 100, height: 100))
        // A face rect at image (0,0,20,20) -> drawn scale 0.5 -> card (25 + 0, 0 + 0, 10, 10).
        let r = cardRect(fromImageRect: CGRect(x: 0, y: 0, width: 20, height: 20), transform: t)
        XCTAssertEqual(r.minX, 25, accuracy: 0.001)
        XCTAssertEqual(r.minY, 0, accuracy: 0.001)
        XCTAssertEqual(r.width, 10, accuracy: 0.001)
        XCTAssertEqual(r.height, 10, accuracy: 0.001)
    }

    func test_cardRect_whenZoomed_scalesAndOffsets() {
        // Simulate a 2x zoom: the drawn image frame the scroll publishes is the fit rect scaled by 2
        // and shifted (pan). Fit for 100x200 in 100x100 is (25,0,50,100); at 2x with a pan it could be
        // e.g. (-10, -40, 100, 200). A marker at image (50,100) (the image centre) must land at the
        // centre of that published frame.
        let frame = CGRect(x: -10, y: -40, width: 100, height: 200)
        let t = ScrollTransform(imageFrameInCard: frame, imageSize: CGSize(width: 100, height: 200), zoomScale: 2)
        let r = cardRect(fromImageRect: CGRect(x: 50, y: 100, width: 0, height: 0), transform: t)
        XCTAssertEqual(r.minX, frame.midX, accuracy: 0.001)
        XCTAssertEqual(r.minY, frame.midY, accuracy: 0.001)
    }

    // MARK: imagePoint — card tap -> image-px (inverse of cardRect)

    func test_imagePoint_atFit_invertsLetterbox() {
        let t = ScrollTransform.fitted(imageSize: CGSize(width: 100, height: 200),
                                       in: CGSize(width: 100, height: 100))
        // Card point (25,0) is the drawn image's top-left -> image (0,0).
        let p = imagePoint(fromCardPoint: CGPoint(x: 25, y: 0), transform: t)
        XCTAssertEqual(p.x, 0, accuracy: 0.001)
        XCTAssertEqual(p.y, 0, accuracy: 0.001)
    }

    func test_imagePoint_cardCentreMapsToImageCentre() {
        let t = ScrollTransform.fitted(imageSize: CGSize(width: 100, height: 200),
                                       in: CGSize(width: 100, height: 100))
        let p = imagePoint(fromCardPoint: CGPoint(x: 50, y: 50), transform: t)
        XCTAssertEqual(p.x, 50, accuracy: 0.001)   // (50-25)/0.5
        XCTAssertEqual(p.y, 100, accuracy: 0.001)  // (50-0)/0.5
    }

    func test_imagePoint_whenZoomed_invertsPublishedFrame() {
        // The published frame's centre maps back to the image centre at any zoom/pan.
        let frame = CGRect(x: -10, y: -40, width: 100, height: 200)
        let t = ScrollTransform(imageFrameInCard: frame, imageSize: CGSize(width: 100, height: 200), zoomScale: 2)
        let p = imagePoint(fromCardPoint: CGPoint(x: frame.midX, y: frame.midY), transform: t)
        XCTAssertEqual(p.x, 50, accuracy: 0.001)
        XCTAssertEqual(p.y, 100, accuracy: 0.001)
    }

    // MARK: round-trips — the real gesture pipeline (place marker, write back dragged ellipse)

    func test_cardRect_imageRect_roundTrip_atFit() {
        let t = ScrollTransform.fitted(imageSize: CGSize(width: 100, height: 200),
                                       in: CGSize(width: 100, height: 100))
        let imgRect = CGRect(x: 12, y: 34, width: 18, height: 22)
        let card = cardRect(fromImageRect: imgRect, transform: t)
        let back = imageRect(fromCardRect: card, transform: t)
        XCTAssertEqual(back.minX, imgRect.minX, accuracy: 0.001)
        XCTAssertEqual(back.minY, imgRect.minY, accuracy: 0.001)
        XCTAssertEqual(back.width, imgRect.width, accuracy: 0.001)
        XCTAssertEqual(back.height, imgRect.height, accuracy: 0.001)
    }

    func test_cardRect_imageRect_roundTrip_whenZoomed() {
        let frame = CGRect(x: -33, y: -71, width: 310, height: 620)   // arbitrary zoomed/panned frame
        let t = ScrollTransform(imageFrameInCard: frame, imageSize: CGSize(width: 100, height: 200), zoomScale: 3.1)
        let imgRect = CGRect(x: 12, y: 34, width: 18, height: 22)
        let card = cardRect(fromImageRect: imgRect, transform: t)
        let back = imageRect(fromCardRect: card, transform: t)
        XCTAssertEqual(back.minX, imgRect.minX, accuracy: 0.001)
        XCTAssertEqual(back.minY, imgRect.minY, accuracy: 0.001)
        XCTAssertEqual(back.width, imgRect.width, accuracy: 0.001)
        XCTAssertEqual(back.height, imgRect.height, accuracy: 0.001)
    }

    func test_imagePoint_cardRect_roundTrip_pointInsideMarker() {
        // tap-to-add then re-project: an image point -> card -> image returns the original.
        let frame = CGRect(x: -33, y: -71, width: 310, height: 620)
        let t = ScrollTransform(imageFrameInCard: frame, imageSize: CGSize(width: 100, height: 200), zoomScale: 3.1)
        let imgPoint = CGPoint(x: 73, y: 155)
        let card = cardRect(fromImageRect: CGRect(origin: imgPoint, size: .zero), transform: t)
        let back = imagePoint(fromCardPoint: CGPoint(x: card.minX, y: card.minY), transform: t)
        XCTAssertEqual(back.x, imgPoint.x, accuracy: 0.001)
        XCTAssertEqual(back.y, imgPoint.y, accuracy: 0.001)
    }

    func test_degenerateTransform_returnsZeroNotNaN() {
        let t = ScrollTransform(imageFrameInCard: .zero, imageSize: .zero, zoomScale: 1)
        XCTAssertEqual(cardRect(fromImageRect: CGRect(x: 1, y: 2, width: 3, height: 4), transform: t), .zero)
        XCTAssertEqual(imagePoint(fromCardPoint: CGPoint(x: 5, y: 6), transform: t), .zero)
        XCTAssertEqual(imageRect(fromCardRect: CGRect(x: 1, y: 2, width: 3, height: 4), transform: t), .zero)
    }

    // MARK: container-space mapping (build 45) — markers live INSIDE the scroll view's zooming container
    //
    // The marker/handle layer is now a UIKit annotation view that is a sibling of the photo image view
    // INSIDE one container; the scroll view zooms the container so markers scale with the photo natively.
    // The annotation view draws in CONTAINER coords (the drawn image at zoom 1), so an image-px rect maps
    // in with a SINGLE scale `containerSize / imagePixelSize` (NO letterbox offset — the container origin
    // IS the image's top-left). Zoom/pan never enter these helpers — the scroll view handles that.

    func test_containerRect_scalesImagePxIntoContainer_noLetterboxOffset() {
        // 100x200 image drawn into a 50x100 container (the aspect-fit size). Scale 0.5 on both axes.
        // image (10,20,20,40) -> container (5,10,10,20). No offset: the container origin is the image's.
        let r = containerRect(fromImageRect: CGRect(x: 10, y: 20, width: 20, height: 40),
                              imageSize: CGSize(width: 100, height: 200),
                              containerSize: CGSize(width: 50, height: 100))
        XCTAssertEqual(r.minX, 5, accuracy: 0.001)
        XCTAssertEqual(r.minY, 10, accuracy: 0.001)
        XCTAssertEqual(r.width, 10, accuracy: 0.001)
        XCTAssertEqual(r.height, 20, accuracy: 0.001)
    }

    func test_imagePointFromContainer_invertsContainerRect() {
        // A container point maps back to image px through the same single scale.
        let imageSize = CGSize(width: 100, height: 200)
        let containerSize = CGSize(width: 50, height: 100)
        let p = imagePoint(fromContainerPoint: CGPoint(x: 5, y: 10), imageSize: imageSize, containerSize: containerSize)
        XCTAssertEqual(p.x, 10, accuracy: 0.001)   // 5 / 0.5
        XCTAssertEqual(p.y, 20, accuracy: 0.001)   // 10 / 0.5
    }

    func test_containerRect_imageRect_roundTrip() {
        // place a marker (image -> container) then write a dragged ellipse back (container -> image).
        let imageSize = CGSize(width: 300, height: 400)
        let containerSize = CGSize(width: 150, height: 200)   // 0.5 scale
        let imgRect = CGRect(x: 33, y: 71, width: 44, height: 55)
        let cont = containerRect(fromImageRect: imgRect, imageSize: imageSize, containerSize: containerSize)
        let back = imageRect(fromContainerRect: cont, imageSize: imageSize, containerSize: containerSize)
        XCTAssertEqual(back.minX, imgRect.minX, accuracy: 0.001)
        XCTAssertEqual(back.minY, imgRect.minY, accuracy: 0.001)
        XCTAssertEqual(back.width, imgRect.width, accuracy: 0.001)
        XCTAssertEqual(back.height, imgRect.height, accuracy: 0.001)
    }

    func test_imagePointFromContainer_containerRect_roundTrip_pointInsideMarker() {
        // tap-to-add then re-project: an image point -> container -> image returns the original. This is
        // exactly the reverse-detect path: the coordinator takes the tap in container space, converts to
        // image px (add), and the new ellipse re-projects back into container space to render.
        let imageSize = CGSize(width: 300, height: 400)
        let containerSize = CGSize(width: 150, height: 200)
        let imgPoint = CGPoint(x: 173, y: 255)
        let cont = containerRect(fromImageRect: CGRect(origin: imgPoint, size: .zero),
                                 imageSize: imageSize, containerSize: containerSize)
        let back = imagePoint(fromContainerPoint: CGPoint(x: cont.minX, y: cont.minY),
                              imageSize: imageSize, containerSize: containerSize)
        XCTAssertEqual(back.x, imgPoint.x, accuracy: 0.001)
        XCTAssertEqual(back.y, imgPoint.y, accuracy: 0.001)
    }

    func test_containerMapping_nonUniformScale_independentAxes() {
        // A container that is NOT a uniform scale of the image (e.g. if the container were stretched):
        // each axis scales independently, and the round-trip still holds.
        let imageSize = CGSize(width: 200, height: 100)
        let containerSize = CGSize(width: 50, height: 60)   // sx 0.25, sy 0.6
        let r = containerRect(fromImageRect: CGRect(x: 40, y: 10, width: 80, height: 20),
                              imageSize: imageSize, containerSize: containerSize)
        XCTAssertEqual(r.minX, 10, accuracy: 0.001)   // 40 * 0.25
        XCTAssertEqual(r.minY, 6, accuracy: 0.001)    // 10 * 0.6
        XCTAssertEqual(r.width, 20, accuracy: 0.001)  // 80 * 0.25
        XCTAssertEqual(r.height, 12, accuracy: 0.001) // 20 * 0.6
        let back = imageRect(fromContainerRect: r, imageSize: imageSize, containerSize: containerSize)
        XCTAssertEqual(back.minX, 40, accuracy: 0.001)
        XCTAssertEqual(back.height, 20, accuracy: 0.001)
    }

    func test_containerMapping_degenerate_returnsZeroNotNaN() {
        XCTAssertEqual(containerRect(fromImageRect: CGRect(x: 1, y: 2, width: 3, height: 4),
                                     imageSize: .zero, containerSize: CGSize(width: 10, height: 10)), .zero)
        XCTAssertEqual(imagePoint(fromContainerPoint: CGPoint(x: 5, y: 6),
                                  imageSize: CGSize(width: 10, height: 10), containerSize: .zero), .zero)
        XCTAssertEqual(imageRect(fromContainerRect: CGRect(x: 1, y: 2, width: 3, height: 4),
                                 imageSize: CGSize(width: 10, height: 10), containerSize: .zero), .zero)
    }

    // MARK: ellipseContains — the manual-blur OVAL hit test (issue #70, symptom 4)
    //
    // A tap on a manual blur zone must count as "on the ellipse" identically for the annotation view's
    // select recogniser AND for the scroll view's single-tap bail, or a corner tap selects-then-
    // deselects (toolbar flicker). Both now test the inscribed OVAL via this helper, so the two agree.
    // This is a privacy-surface interaction (manual blur is the human backstop for a missed face), so
    // the hit shape is worth pinning in a test.

    func test_ellipseContains_centreIsInside() {
        XCTAssertTrue(ellipseContains(CGPoint(x: 50, y: 50), in: CGRect(x: 0, y: 0, width: 100, height: 100)))
    }

    func test_ellipseContains_corner_isOutside_butBoundingRectWouldContain() {
        // The bounding-rect corner (1,1) is INSIDE the rect but OUTSIDE the inscribed circle — this is the
        // exact case the old `imageRect.contains` got wrong: it claimed the corner as a select while the
        // drawn oval did not, so select and bail disagreed.
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertTrue(rect.contains(CGPoint(x: 1, y: 1)))          // bounding rect: yes
        XCTAssertFalse(ellipseContains(CGPoint(x: 1, y: 1), in: rect))   // oval: no
    }

    func test_ellipseContains_edgeMidpoints_areInside() {
        // The four points where the oval touches its bounding rect's edge midpoints are on the boundary
        // (<= 1), so they count as inside.
        let rect = CGRect(x: 0, y: 0, width: 100, height: 60)
        XCTAssertTrue(ellipseContains(CGPoint(x: 0, y: 30), in: rect))    // left mid
        XCTAssertTrue(ellipseContains(CGPoint(x: 100, y: 30), in: rect))  // right mid
        XCTAssertTrue(ellipseContains(CGPoint(x: 50, y: 0), in: rect))    // top mid
        XCTAssertTrue(ellipseContains(CGPoint(x: 50, y: 60), in: rect))   // bottom mid
    }

    func test_ellipseContains_respectsOffsetOrigin() {
        // The maths uses rect.midX/midY, so a non-zero origin works without the caller normalising.
        let rect = CGRect(x: 200, y: 300, width: 80, height: 40)
        XCTAssertTrue(ellipseContains(CGPoint(x: 240, y: 320), in: rect))   // centre
        XCTAssertFalse(ellipseContains(CGPoint(x: 201, y: 301), in: rect))  // near a corner
    }

    func test_ellipseContains_degenerateRect_isNeverHit() {
        XCTAssertFalse(ellipseContains(CGPoint(x: 0, y: 0), in: .zero))
        XCTAssertFalse(ellipseContains(CGPoint(x: 5, y: 0), in: CGRect(x: 0, y: 0, width: 10, height: 0)))
    }
}
