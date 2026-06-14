import XCTest
import CoreGraphics
@testable import MyClick

/// Pure geometry tests for the floating tool pill's snap / normalize / resolve laws. No SwiftUI, no host.
final class PillSnapTests: XCTestCase {
    private let safe = CGRect(x: 0, y: 0, width: 400, height: 800)
    private let pill = CGSize(width: 52, height: 52)
    private let margin: CGFloat = 10

    func test_snap_picksNearestEdge_eachSide() {
        // A point hugging each edge snaps to THAT edge.
        XCTAssertEqual(PillSnap.snap(point: CGPoint(x: 5, y: 400), in: safe, pillSize: pill, margin: margin).edge, .leading)
        XCTAssertEqual(PillSnap.snap(point: CGPoint(x: 395, y: 400), in: safe, pillSize: pill, margin: margin).edge, .trailing)
        XCTAssertEqual(PillSnap.snap(point: CGPoint(x: 200, y: 5), in: safe, pillSize: pill, margin: margin).edge, .top)
        XCTAssertEqual(PillSnap.snap(point: CGPoint(x: 200, y: 795), in: safe, pillSize: pill, margin: margin).edge, .bottom)
    }

    func test_snap_corners_pickAnAdjacentEdge() {
        // A corner is equidistant-ish to two edges; the law picks one deterministically (whichever min hits
        // first). We only assert it is one of the two adjacent edges, never a far one.
        let topLeft = PillSnap.snap(point: CGPoint(x: 2, y: 2), in: safe, pillSize: pill, margin: margin).edge
        XCTAssertTrue(topLeft == .leading || topLeft == .top)
        let bottomRight = PillSnap.snap(point: CGPoint(x: 398, y: 798), in: safe, pillSize: pill, margin: margin).edge
        XCTAssertTrue(bottomRight == .trailing || bottomRight == .bottom)
    }

    func test_snap_leadingEdge_pinsXAndKeepsYInside() {
        // A release hugging the leading edge near the vertical middle snaps to leading, pins x a margin in,
        // and leaves y untouched (already inside).
        let r = PillSnap.snap(point: CGPoint(x: 1, y: 400), in: safe, pillSize: pill, margin: margin)
        XCTAssertEqual(r.edge, .leading)
        XCTAssertEqual(r.point.x, safe.minX + pill.width / 2 + margin, accuracy: 0.001)
        XCTAssertEqual(r.point.y, 400, accuracy: 0.001)
        // Fully inside.
        XCTAssertGreaterThanOrEqual(r.point.y, safe.minY + pill.height / 2 + margin - 0.001)
        XCTAssertLessThanOrEqual(r.point.y, safe.maxY - pill.height / 2 - margin + 0.001)
    }

    func test_resolve_clampsExtremeStoredFraction_insideSafeFrame() {
        // A persisted rest whose free-axis fraction sits at the very edge (0) resolves to a clamped, fully
        // on-screen point — the half-pill + margin keeps it inside even at the extreme.
        let rest = PillRest(anchorUnit: CGPoint(x: 1, y: 0), edge: .trailing)
        let p = PillSnap.resolve(rest, in: safe, pillSize: pill, margin: margin)
        XCTAssertEqual(p.x, safe.maxX - pill.width / 2 - margin, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(p.y, safe.minY + pill.height / 2 + margin - 0.001)   // clamped down from 0
    }

    func test_normalizeThenResolve_roundTrips_sameGeometry() {
        let snapped = PillSnap.snap(point: CGPoint(x: 395, y: 600), in: safe, pillSize: pill, margin: margin)
        let rest = PillSnap.normalize(point: snapped.point, edge: snapped.edge, in: safe)
        let resolved = PillSnap.resolve(rest, in: safe, pillSize: pill, margin: margin)
        XCTAssertEqual(resolved.x, snapped.point.x, accuracy: 0.5)
        XCTAssertEqual(resolved.y, snapped.point.y, accuracy: 0.5)
    }

    func test_normalize_survivesScreenSizeChange() {
        // Normalize against one frame, resolve against a DIFFERENT frame: the pill must land on-screen, on the
        // same edge, roughly the same FRACTION down — proving the persisted rest survives a geometry change.
        let snapped = PillSnap.snap(point: CGPoint(x: 398, y: 200), in: safe, pillSize: pill, margin: margin)
        let rest = PillSnap.normalize(point: snapped.point, edge: snapped.edge, in: safe)
        XCTAssertEqual(rest.edge, .trailing)

        let bigger = CGRect(x: 0, y: 0, width: 600, height: 1200)
        let resolved = PillSnap.resolve(rest, in: bigger, pillSize: pill, margin: margin)
        // Still pinned to the trailing edge of the NEW frame.
        XCTAssertEqual(resolved.x, bigger.maxX - pill.width / 2 - margin, accuracy: 0.001)
        // Free-axis fraction preserved (~0.25 down) within the bigger frame.
        let fraction = (resolved.y - bigger.minY) / bigger.height
        XCTAssertEqual(fraction, 0.25, accuracy: 0.02)
        // And it is fully inside.
        XCTAssertGreaterThanOrEqual(resolved.y, bigger.minY)
        XCTAssertLessThanOrEqual(resolved.y, bigger.maxY)
    }

    func test_defaultRest_isLayoutSafe_forEverySurface() {
        for surface in PillSurface.allCases {
            let rest = PillRest.defaultRest(for: surface)
            XCTAssertGreaterThanOrEqual(rest.anchorUnit.x, 0)
            XCTAssertLessThanOrEqual(rest.anchorUnit.x, 1)
            XCTAssertGreaterThanOrEqual(rest.anchorUnit.y, 0)
            XCTAssertLessThanOrEqual(rest.anchorUnit.y, 1)
            // Resolving the default lands fully inside the safe frame.
            let p = PillSnap.resolve(rest, in: safe, pillSize: pill, margin: margin)
            XCTAssertGreaterThanOrEqual(p.x, safe.minX)
            XCTAssertLessThanOrEqual(p.x, safe.maxX)
            XCTAssertGreaterThanOrEqual(p.y, safe.minY)
            XCTAssertLessThanOrEqual(p.y, safe.maxY)
        }
    }

    func test_degenerateSafeFrame_doesNotCrash() {
        let empty = CGRect.zero
        let snapped = PillSnap.snap(point: .zero, in: empty, pillSize: pill, margin: margin)
        XCTAssertEqual(snapped.edge, .leading)
        let rest = PillSnap.normalize(point: .zero, edge: .leading, in: empty)
        XCTAssertEqual(rest.anchorUnit, .zero)
        _ = PillSnap.resolve(rest, in: empty, pillSize: pill, margin: margin)
    }
}
