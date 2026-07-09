import XCTest
import CoreGraphics
@testable import MyClick

/// The reusable brush mask's geometry (Obscure Styles design spec section 4.1). Pure value type — the
/// camera-less simulator can't segment synthetic images, but this proves the LOGIC the DoF keep-resolver
/// and the removal tracer both depend on: hit-testing, the ROI, and the render-key fingerprint.
final class PersonBrushMaskTests: XCTestCase {

    private let unit = CGSize(width: 1, height: 1)

    func test_empty_byDefault_andAfterEmptyStroke() {
        var m = PersonBrushMask()
        XCTAssertTrue(m.isEmpty)
        m.beginStroke(radius: 0.1)                 // opened but no points yet
        XCTAssertTrue(m.isEmpty)
        m.extend(to: CGPoint(x: 0.5, y: 0.5), radius: 0.1)
        XCTAssertFalse(m.isEmpty)
    }

    // MARK: - configured brush size (item 4)

    func test_defaultBrushRadius_isFinerThanTheOldThickDefault() {
        // The default was 0.06 (~12% of the long edge drawn) — too thick; item 4 makes it finer.
        XCTAssertEqual(PersonBrushOverlay.defaultRadiusFraction, 0.025, accuracy: 0.0001)
        XCTAssertLessThan(PersonBrushOverlay.defaultRadiusFraction, 0.06, "the new default is finer than the old")
        XCTAssertLessThan(PersonBrushOverlay.minRadiusFraction, PersonBrushOverlay.maxRadiusFraction)
    }

    func test_maskRadius_honoursTheConfiguredSize() throws {
        // A stroke built with the configured radius carries EXACTLY that radius, and a finer radius draws a
        // narrower footprint than a thicker one (the mask honours the size the user picked).
        var fine = PersonBrushMask()
        fine.beginStroke(radius: PersonBrushOverlay.minRadiusFraction)
        fine.extend(to: CGPoint(x: 0.5, y: 0.5), radius: PersonBrushOverlay.minRadiusFraction)
        let firstRadius = try XCTUnwrap(fine.strokes.first?.radius)
        XCTAssertEqual(firstRadius, PersonBrushOverlay.minRadiusFraction, accuracy: 0.0001)

        let size = CGSize(width: 100, height: 100)
        // A far rect that a THICK brush would reach but a FINE brush would not — proving the radius drives reach.
        let farRect = CGRect(x: 56, y: 48, width: 2, height: 2)   // ~6px from the (50,50) centre
        let thin = PersonBrushMask(strokes: [.dab(atNormalized: CGPoint(x: 0.5, y: 0.5), radius: 0.02)]) // 2px
        let thick = PersonBrushMask(strokes: [.dab(atNormalized: CGPoint(x: 0.5, y: 0.5), radius: 0.08)]) // 8px
        XCTAssertFalse(thin.intersects(pixelRect: farRect, imageSize: size), "a fine brush doesn't reach as far")
        XCTAssertTrue(thick.intersects(pixelRect: farRect, imageSize: size), "a thick brush reaches further")
    }

    func test_extend_clampsPointsIntoTheUnitSquare() {
        var m = PersonBrushMask()
        m.extend(to: CGPoint(x: 1.7, y: -0.4), radius: 0.1)
        XCTAssertEqual(m.strokes.first?.points.first, CGPoint(x: 1, y: 0))
    }

    func test_intersects_discOverRect_isHit_andMissOutside() {
        // A dab centred at (0.5,0.5) with radius 0.1 in a 100x100 image → centre (50,50), r=10px.
        let m = PersonBrushMask(strokes: [.dab(atNormalized: CGPoint(x: 0.5, y: 0.5), radius: 0.1)])
        let size = CGSize(width: 100, height: 100)
        XCTAssertTrue(m.intersects(pixelRect: CGRect(x: 45, y: 45, width: 10, height: 10), imageSize: size))
        // A rect whose nearest point is >10px away is a clean miss.
        XCTAssertFalse(m.intersects(pixelRect: CGRect(x: 70, y: 70, width: 5, height: 5), imageSize: size))
    }

    func test_intersects_reachesRectViaRadius_notJustCentreContainment() {
        // Centre (0.2,0.2) → (20,20) in a 100px image, radius 0.15 → 15px. A rect starting at x=30 is 10px
        // away from the centre horizontally — within reach of the 15px radius even though the centre is
        // outside the rect. This is the "brush the edge of a person" case.
        let m = PersonBrushMask(strokes: [.dab(atNormalized: CGPoint(x: 0.2, y: 0.2), radius: 0.15)])
        let size = CGSize(width: 100, height: 100)
        XCTAssertTrue(m.intersects(pixelRect: CGRect(x: 30, y: 15, width: 10, height: 10), imageSize: size))
    }

    func test_normalizedROI_padsByRadius_andClampsToUnitSquare() {
        let m = PersonBrushMask(strokes: [.dab(atNormalized: CGPoint(x: 0.05, y: 0.5), radius: 0.2)])
        let roi = m.normalizedROI
        XCTAssertNotNil(roi)
        // Left edge clamps to 0 (0.05 - 0.2 = -0.15 → 0); the box stays inside the unit square.
        XCTAssertEqual(roi!.minX, 0, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(roi!.minY, 0)
        XCTAssertLessThanOrEqual(roi!.maxX, 1)
    }

    func test_normalizedROI_nilWhenEmpty() {
        XCTAssertNil(PersonBrushMask().normalizedROI)
        XCTAssertNil(PersonBrushMask().pixelROI(imageSize: CGSize(width: 10, height: 10)))
    }

    func test_pixelROI_scalesToImage() {
        let m = PersonBrushMask(strokes: [.dab(atNormalized: CGPoint(x: 0.5, y: 0.5), radius: 0.1)])
        let roi = m.pixelROI(imageSize: CGSize(width: 200, height: 100))
        XCTAssertNotNil(roi)
        // centre (100,50); pad 0.1 → 20px in x, 10px in y.
        XCTAssertEqual(roi!.midX, 100, accuracy: 1e-6)
        XCTAssertEqual(roi!.midY, 50, accuracy: 1e-6)
    }

    func test_fingerprint_stableForEqualMasks_changesOnEdit() {
        let a = PersonBrushMask(strokes: [.dab(atNormalized: CGPoint(x: 0.3, y: 0.3), radius: 0.1)])
        let b = PersonBrushMask(strokes: [.dab(atNormalized: CGPoint(x: 0.3, y: 0.3), radius: 0.1)])
        XCTAssertEqual(a.fingerprint, b.fingerprint)
        var c = a
        c.extend(to: CGPoint(x: 0.6, y: 0.6), radius: 0.1)
        XCTAssertNotEqual(a.fingerprint, c.fingerprint, "a new stroke point must change the fingerprint")
        XCTAssertNotEqual(PersonBrushMask().fingerprint, a.fingerprint)
    }
}
