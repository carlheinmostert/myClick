import XCTest
import CoreGraphics
@testable import MyClick
import RecognitionKit

/// The subject-only mask (spec §10's b2 contract): pure geometry, the CoreImage compositor's
/// sharp-inside / blurred-outside guarantee, the masked context crop the snapshots and sidecars
/// share, and the shared matcher-marker display mapping.
final class SubjectMaskTests: XCTestCase {

    // MARK: - Geometry: expansion + clamping

    func test_subjectRegion_expandsByMarginEachSide() {
        let box = CGRect(x: 100, y: 100, width: 50, height: 40)
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let region = SubjectMaskGeometry.subjectRegion(faceBox: box, margin: 0.5, within: bounds)
        XCTAssertEqual(region, CGRect(x: 75, y: 80, width: 100, height: 80),
                       "half the box's width/height is added on each side")
    }

    func test_subjectRegion_clampsAtFrameEdges() {
        let box = CGRect(x: 0, y: 0, width: 60, height: 60)
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let region = SubjectMaskGeometry.subjectRegion(faceBox: box, margin: 0.5, within: bounds)
        XCTAssertEqual(region, CGRect(x: 0, y: 0, width: 90, height: 90),
                       "the expansion clamps to the frame, never spills outside")
    }

    func test_contextRect_clampsAtFrameEdges() {
        let box = CGRect(x: 150, y: 150, width: 50, height: 50)
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = SubjectMaskGeometry.contextRect(faceBox: box, margin: 0.9, within: bounds)
        XCTAssertEqual(context.maxX, 200)
        XCTAssertEqual(context.maxY, 200)
        XCTAssertEqual(context.minX, 105, "the off-edge side still gets its full margin")
    }

    func test_matcherRect_isSquaredAboutTheFaceCentre() {
        let box = CGRect(x: 100, y: 100, width: 40, height: 60)   // taller than wide
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let rect = SubjectMaskGeometry.matcherRect(faceBox: box, within: bounds, marginFraction: 0.25)
        XCTAssertEqual(rect.width, rect.height, "the matcher extent is square")
        XCTAssertEqual(rect.width, 90, "side = the larger expanded dimension (60 * 1.5)")
        XCTAssertEqual(rect.midX, box.midX, accuracy: 0.001)
        XCTAssertEqual(rect.midY, box.midY, accuracy: 0.001)
    }

    // MARK: - matcherRect edge cases (#358)

    /// A wider-than-tall face, centred well inside the frame: the square takes the LARGER
    /// (width-led) side, stays square, and remains centred on the face. Counterpart to the
    /// taller-than-wide case above, so both branches of `max(width, height)` are exercised.
    func test_matcherRect_widerThanTall_squaresOnTheWidth() {
        let box = CGRect(x: 80, y: 100, width: 80, height: 40)   // wider than tall
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = SubjectMaskGeometry.matcherRect(faceBox: box, within: bounds, marginFraction: 0.25)
        XCTAssertEqual(rect.width, rect.height, "the matcher extent is square")
        // expanded width = 80 * (1 + 2*0.25) = 120; side = the larger (width-led) dimension.
        XCTAssertEqual(rect.width, 120, "side = the larger expanded dimension (80 * 1.5)")
        XCTAssertEqual(rect.midX, box.midX, accuracy: 0.001, "still centred on the face in X")
        XCTAssertEqual(rect.midY, box.midY, accuracy: 0.001, "still centred on the face in Y")
        // Squared about the face centre AND fully inside the frame.
        XCTAssertTrue(bounds.contains(rect), "the matcher extent stays inside the stored image")
    }

    /// A face near the TOP-LEFT corner: the squared box would spill past the origin, so the
    /// returned rect is clamped to the frame (origin pinned to 0,0). The clamp is the documented
    /// invariant — the matcher extent never reaches outside the stored image.
    func test_matcherRect_cornerFace_clampsWithinBounds() {
        let box = CGRect(x: 0, y: 0, width: 40, height: 30)   // hard against the top-left corner
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = SubjectMaskGeometry.matcherRect(faceBox: box, within: bounds, marginFraction: 0.5)
        // The squared extent (side = 60) would start at negative coords; the clamp pins it to 0,0.
        XCTAssertEqual(rect.minX, 0, "the off-origin side is clamped to the frame edge")
        XCTAssertEqual(rect.minY, 0, "the off-origin side is clamped to the frame edge")
        XCTAssertEqual(rect, CGRect(x: 0, y: 0, width: 60, height: 55),
                       "clamped to the part of the squared box that lies inside the frame")
        // Invariant: the clamped rect is wholly inside the stored image, on every side.
        XCTAssertTrue(bounds.contains(rect), "the matcher extent never spills outside the frame")
        XCTAssertGreaterThanOrEqual(rect.minX, bounds.minX)
        XCTAssertGreaterThanOrEqual(rect.minY, bounds.minY)
        XCTAssertLessThanOrEqual(rect.maxX, bounds.maxX)
        XCTAssertLessThanOrEqual(rect.maxY, bounds.maxY)
    }

    /// A face flush against the RIGHT edge: the square overshoots the frame on one side and is
    /// clamped to the edge (maxX pinned to the bound). The clamped rect is no longer square — the
    /// "squared about the centre" invariant describes the pre-clamp extent; the clamp wins at the
    /// boundary so a sharp crop never reaches outside the image.
    func test_matcherRect_boundaryClampsToFrameEdge() {
        let box = CGRect(x: 190, y: 90, width: 20, height: 20)   // right edge of a 200-wide frame
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = SubjectMaskGeometry.matcherRect(faceBox: box, within: bounds, marginFraction: 0.5)
        // Squared extent: side = 40, centred at (200, 100) -> x:180..220, clipped at maxX = 200.
        XCTAssertEqual(rect, CGRect(x: 180, y: 80, width: 20, height: 40),
                       "the overshooting side is clamped to the frame edge (width loses 20)")
        XCTAssertEqual(rect.maxX, bounds.maxX, "the clamped edge sits exactly on the frame boundary")
        XCTAssertTrue(bounds.contains(rect), "the matcher extent stays inside the stored image")
    }

    /// Degenerate boundary: a face entirely OUTSIDE the frame. `CGRect.intersection` returns the
    /// NULL rect when the squared extent shares no area with the bounds — NOT `.zero`.
    ///
    /// NOTE (#358): this asserts the *current* behaviour, not a claim that a null rect is the right
    /// contract. A caller that treats the result as a valid in-frame crop (e.g. `cropping(to:)`)
    /// would get nil/no crop from a null rect rather than an empty-but-located rect. In practice a
    /// detected face box is always inside the frame, so this path is defensive — flagged here so the
    /// invariant is documented, not silently relied upon.
    func test_matcherRect_faceFullyOutsideFrame_returnsNullRect() {
        let box = CGRect(x: 300, y: 300, width: 40, height: 40)   // wholly outside a 200x200 frame
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = SubjectMaskGeometry.matcherRect(faceBox: box, within: bounds, marginFraction: 0.25)
        XCTAssertTrue(rect.isNull, "no overlap with the frame yields the null rect (current behaviour)")
        XCTAssertTrue(rect.isEmpty, "the null rect is empty")
    }

    func test_featherWidth_isAFractionOfTheLargerSide() {
        let region = CGRect(x: 0, y: 0, width: 100, height: 250)
        XCTAssertEqual(SubjectMaskGeometry.featherWidth(for: region, edgeFeather: 0.12), 30,
                       "feather = edgeFeather x the region's larger side (the plumbed dial)")
    }

    // MARK: - Compositor: sharp inside, blurred outside, fail-closed

    /// A high-contrast checkerboard, so a Gaussian blur measurably changes pixels everywhere.
    private func checkerboard(_ side: Int = 240, cell: Int = 8) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for y in stride(from: 0, to: side, by: cell) {
            for x in stride(from: 0, to: side, by: cell) {
                let on = ((x / cell) + (y / cell)) % 2 == 0
                ctx.setFillColor(red: on ? 0.95 : 0.05, green: on ? 0.95 : 0.05,
                                 blue: on ? 0.95 : 0.05, alpha: 1)
                ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
            }
        }
        return ctx.makeImage()!
    }

    /// Read one pixel's RGB (0-255) at top-left-origin coordinates.
    private func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        var data = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // CGContext draws bottom-left origin: position the image so (x, y) lands on the 1x1 canvas.
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y),
                                   width: image.width, height: image.height))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }

    private func channelDelta(_ a: (r: Int, g: Int, b: Int), _ b: (r: Int, g: Int, b: Int)) -> Int {
        max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b))
    }

    func test_composite_nilRegion_blursTheWholeFrame() throws {
        let frame = checkerboard()
        let out = try XCTUnwrap(SubjectBlurCompositor().composite(frame: frame, sharpRegion: nil))
        XCTAssertEqual(out.width, frame.width)
        XCTAssertEqual(out.height, frame.height)
        // Fail-closed form: every sampled point — centre and corners — is altered by the blur.
        for (x, y) in [(120, 120), (8, 8), (231, 231), (8, 231)] {
            XCTAssertGreaterThan(channelDelta(pixel(out, x: x, y: y), pixel(frame, x: x, y: y)), 10,
                                 "(\(x),\(y)) must be blurred when no subject region exists")
        }
    }

    func test_composite_keepsTheSubjectRegionSharp_andBlursOutside() throws {
        let frame = checkerboard()
        let region = CGRect(x: 60, y: 60, width: 120, height: 120)
        let out = try XCTUnwrap(SubjectBlurCompositor().composite(frame: frame, sharpRegion: region))
        // Deep inside the region (past the inward feather band): identical to the original.
        XCTAssertLessThanOrEqual(channelDelta(pixel(out, x: 120, y: 120), pixel(frame, x: 120, y: 120)), 2,
                                 "the region's interior stays pixel-sharp")
        // Outside the region: measurably blurred (the checkerboard's contrast collapses).
        for (x, y) in [(10, 10), (230, 10), (10, 230), (230, 230)] {
            XCTAssertGreaterThan(channelDelta(pixel(out, x: x, y: y), pixel(frame, x: x, y: y)), 10,
                                 "(\(x),\(y)) is outside the subject region and must be blurred")
        }
    }

    func test_composite_regionClampedAtFrameEdge_stillRenders() throws {
        let frame = checkerboard()
        // A region spilling past the frame is clamped, not a crash and not a reveal.
        let region = CGRect(x: -40, y: -40, width: 120, height: 120)
        let out = try XCTUnwrap(SubjectBlurCompositor().composite(frame: frame, sharpRegion: region))
        XCTAssertGreaterThan(channelDelta(pixel(out, x: 230, y: 230), pixel(frame, x: 230, y: 230)), 10,
                             "far outside the clamped region stays blurred")
    }

    // MARK: - Masked context (the snapshot + sidecar image)

    func test_maskedContext_cropsTheContextBox_andReportsTheMatcherRect() throws {
        let frame = checkerboard(400)
        let faceBox = CGRect(x: 150, y: 150, width: 80, height: 80)
        let masked = try XCTUnwrap(SubjectBlurCompositor().maskedContext(frame: frame, faceBox: faceBox))

        let bounds = CGRect(x: 0, y: 0, width: 400, height: 400)
        let expectedContext = SubjectMaskGeometry.contextRect(
            faceBox: faceBox, margin: EnrolmentModel.reviewContextMargin, within: bounds)
        XCTAssertEqual(CGFloat(masked.image.width), expectedContext.width)
        XCTAssertEqual(CGFloat(masked.image.height), expectedContext.height)

        // The matcher rect is expressed in the crop's own pixel space and sits fully inside it.
        let cropBounds = CGRect(x: 0, y: 0, width: masked.image.width, height: masked.image.height)
        XCTAssertTrue(cropBounds.contains(masked.matcherRect),
                      "matcherRect must locate the aligned crop INSIDE the stored image")
        XCTAssertFalse(masked.matcherRect.isEmpty)
    }

    func test_maskedContext_blursOutsideTheSubject_keepsTheMatcherCropSharp() throws {
        let frame = checkerboard(400)
        let faceBox = CGRect(x: 150, y: 150, width: 80, height: 80)
        let masked = try XCTUnwrap(SubjectBlurCompositor().maskedContext(frame: frame, faceBox: faceBox))

        let bounds = CGRect(x: 0, y: 0, width: 400, height: 400)
        let context = SubjectMaskGeometry.contextRect(
            faceBox: faceBox, margin: EnrolmentModel.reviewContextMargin, within: bounds)
        let unmasked = try XCTUnwrap(frame.cropping(to: context))

        // The matcher-crop centre (the face) is untouched — §4.8 re-embedding reads this region.
        let mx = Int(masked.matcherRect.midX), my = Int(masked.matcherRect.midY)
        XCTAssertLessThanOrEqual(channelDelta(pixel(masked.image, x: mx, y: my),
                                              pixel(unmasked, x: mx, y: my)), 2,
                                 "the matcher-crop region stays sharp in the stored image")

        // The context's corners (bystander territory) are altered — blurred before persistence.
        let w = masked.image.width, h = masked.image.height
        for (x, y) in [(4, 4), (w - 5, 4), (4, h - 5), (w - 5, h - 5)] {
            XCTAssertGreaterThan(channelDelta(pixel(masked.image, x: x, y: y),
                                              pixel(unmasked, x: x, y: y)), 10,
                                 "(\(x),\(y)) is outside the subject region and must be blurred")
        }
    }

    // MARK: - Marker display mapping (shared between review and gallery)

    func test_markerTransform_fill_scalesAndCentreCrops() {
        // 100x50 image into an 80x80 square, scaledToFill: scale = 1.6 (height-led), x overflows.
        let mapped = MarkerTransform.mapped(rect: CGRect(x: 10, y: 10, width: 20, height: 20),
                                            imageSize: CGSize(width: 100, height: 50),
                                            displaySize: CGSize(width: 80, height: 80),
                                            fill: true)
        XCTAssertEqual(mapped, CGRect(x: 10 * 1.6 - 40, y: 16, width: 32, height: 32))
    }

    func test_markerTransform_fit_scalesAndLetterboxes() {
        // 100x50 image into an 80x80 square, scaledToFit: scale = 0.8 (width-led), y letterboxes.
        let mapped = MarkerTransform.mapped(rect: CGRect(x: 10, y: 10, width: 20, height: 20),
                                            imageSize: CGSize(width: 100, height: 50),
                                            displaySize: CGSize(width: 80, height: 80),
                                            fill: false)
        XCTAssertEqual(mapped, CGRect(x: 8, y: 8 + 20, width: 16, height: 16))
    }

    func test_markerTransform_degenerateSizes_returnNil() {
        XCTAssertNil(MarkerTransform.mapped(rect: .zero, imageSize: .zero,
                                            displaySize: CGSize(width: 10, height: 10), fill: true))
        XCTAssertNil(MarkerTransform.mapped(rect: .zero, imageSize: CGSize(width: 10, height: 10),
                                            displaySize: .zero, fill: false))
    }
}
