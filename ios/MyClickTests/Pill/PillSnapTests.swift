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

    func test_twoRowChrome_bottomClamp_keepsFullFrameInsideNarrowSafeAreas() {
        for screenWidth in [375.0, 390.0, 402.0] {
            let safe = CGRect(x: 8, y: 47, width: screenWidth - 16, height: 700)
            let layout = PillChromeL1Layout.resolve(
                toolIDs: (0..<6).map { "tool.\($0)" },
                availableWidth: safe.width,
                navigationWidth: PillChromeL1Layout.navigationWidth(
                    showsOutHandle: true,
                    showsDepthBreadcrumb: true
                ),
                showsHub: true,
                showsCollapse: true
            )
            XCTAssertEqual(layout.rowCount, 2)
            let size = CGSize(
                width: layout.totalWidth,
                height: layout.chromeHeight(barHeight: 46, toolHeight: 34, lineSpacing: 6)
            )
            let frame = PillFloat.clampedFrame(
                around: CGPoint(x: safe.maxX + 500, y: safe.maxY + 500),
                in: safe,
                size: size,
                margin: 4
            )

            XCTAssertGreaterThanOrEqual(frame.minX, safe.minX + 4 - 0.001)
            XCTAssertLessThanOrEqual(frame.maxX, safe.maxX - 4 + 0.001)
            XCTAssertLessThanOrEqual(frame.maxY, safe.maxY - 4 + 0.001)
            XCTAssertGreaterThanOrEqual(frame.minY, safe.minY + 4 - 0.001)
        }
    }

    func test_twoRowChrome_topResolve_keepsFullFrameInsideNarrowSafeAreas() {
        for screenWidth in [375.0, 390.0, 402.0] {
            let safe = CGRect(x: 8, y: 47, width: screenWidth - 16, height: 700)
            let layout = PillChromeL1Layout.resolve(
                toolIDs: (0..<6).map { "tool.\($0)" },
                availableWidth: safe.width,
                navigationWidth: PillChromeL1Layout.navigationWidth(
                    showsOutHandle: true,
                    showsDepthBreadcrumb: true
                ),
                showsHub: true,
                showsCollapse: true
            )
            XCTAssertEqual(layout.rowCount, 2)
            let size = CGSize(
                width: layout.totalWidth,
                height: layout.chromeHeight(barHeight: 46, toolHeight: 34, lineSpacing: 6)
            )
            let frame = PillFloat.resolveFrame(
                anchorUnit: CGPoint(x: 0, y: 0),
                in: safe,
                size: size,
                margin: 4
            )

            XCTAssertGreaterThanOrEqual(frame.minX, safe.minX + 4 - 0.001)
            XCTAssertLessThanOrEqual(frame.maxX, safe.maxX - 4 + 0.001)
            XCTAssertGreaterThanOrEqual(frame.minY, safe.minY + 4 - 0.001)
            XCTAssertLessThanOrEqual(frame.maxY, safe.maxY - 4 + 0.001)
        }
    }

    func test_singleRowFrame_preservesExistingCentrePlacement() {
        let size = CGSize(width: 300, height: 46)
        let desired = CGPoint(x: 200, y: 300)
        let frame = PillFloat.clampedFrame(around: desired, in: safe, size: size, margin: 4)

        XCTAssertEqual(frame.midX, desired.x, accuracy: 0.001)
        XCTAssertEqual(frame.midY, desired.y, accuracy: 0.001)
        XCTAssertEqual(frame.minY, desired.y - 23, accuracy: 0.001)
    }

    /// X26 — prefer south when there is room below L1 for the L2 growth.
    func test_l2Expand_prefersSouth_whenRoomBelow() {
        let l1 = CGRect(x: 100, y: 200, width: 280, height: 46)
        let dir = PillFloat.chooseL2ExpandDirection(
            l1Frame: l1, expandedHeight: 160, in: safe, margin: 4)
        XCTAssertEqual(dir, .south)
        let session = PillFloat.beginL2ExpandSession(
            l1Frame: l1, expandedHeight: 160, in: safe, margin: 4)
        let frame = PillFloat.resolveFrame(session: session, size: CGSize(width: 280, height: 160))
        XCTAssertEqual(frame.minY, l1.minY, accuracy: 0.001, "south freeze keeps L1 top edge")
        XCTAssertEqual(frame.minX, l1.minX, accuracy: 0.001, "X never recentres")
        XCTAssertEqual(frame.height, 160, accuracy: 0.001)
    }

    /// X26 — fall back to north when south would clip past the safe bottom.
    func test_l2Expand_fallsBackNorth_whenNearBottom() {
        let l1 = CGRect(x: 100, y: 720, width: 280, height: 46)
        let dir = PillFloat.chooseL2ExpandDirection(
            l1Frame: l1, expandedHeight: 160, in: safe, margin: 4)
        XCTAssertEqual(dir, .north)
        let session = PillFloat.beginL2ExpandSession(
            l1Frame: l1, expandedHeight: 160, in: safe, margin: 4)
        let frame = PillFloat.resolveFrame(session: session, size: CGSize(width: 280, height: 160))
        XCTAssertEqual(frame.maxY, l1.maxY, accuracy: 0.001, "north freeze keeps L1 bottom edge")
        XCTAssertEqual(frame.minX, l1.minX, accuracy: 0.001)
    }

    /// X26 — Island as north obstruction forces south when north room is gone.
    func test_l2Expand_islandNorthObstruction_prefersSouth() {
        let l1 = CGRect(x: 100, y: 80, width: 280, height: 46)
        let islandBottom: CGFloat = 70
        let dir = PillFloat.chooseL2ExpandDirection(
            l1Frame: l1, expandedHeight: 200, in: safe, margin: 4,
            northObstructionMaxY: islandBottom)
        XCTAssertEqual(dir, .south, "Island blocking north → expand south")
    }

    /// X26 — More L2 (3 caption tiles) near the bottom must prefer north; the old +96pt
    /// under-estimate falsely picked south and clipped (build 1616 Fail).
    func test_l2Expand_moreCaptionNearBottom_usesEstimate_prefersNorth() {
        let l1 = CGRect(x: 80, y: 700, width: 300, height: 46)
        let l2H = PillFloat.estimateL2PanelHeight(
            nodeCount: 3, chrome: .captionStatus, canGoBack: false, capsuleWidth: 300)
        XCTAssertGreaterThanOrEqual(l2H, 100, "More L2 is taller than the old +96 fudge")
        let expanded = l1.height + l2H
        let dir = PillFloat.chooseL2ExpandDirection(
            l1Frame: l1, expandedHeight: expanded, in: safe, margin: 4)
        XCTAssertEqual(dir, .north)
    }

    /// X26 — mid-screen More L2 with ample south room still prefers south.
    func test_l2Expand_moreCaptionMidScreen_prefersSouth() {
        let l1 = CGRect(x: 80, y: 280, width: 300, height: 46)
        let l2H = PillFloat.estimateL2PanelHeight(
            nodeCount: 3, chrome: .captionStatus, canGoBack: false, capsuleWidth: 300)
        let dir = PillFloat.chooseL2ExpandDirection(
            l1Frame: l1, expandedHeight: l1.height + l2H, in: safe, margin: 4)
        XCTAssertEqual(dir, .south)
    }

    /// X35 — while L2/L3 hangs as an overlay, resting placement must keep the L1-sized frame
    /// (opening Styles must not grow the layout footprint that shoves Streams down).
    func test_l2Expand_restingFrame_staysL1Height_whenChromeOverlays() {
        let l1 = CGRect(x: 100, y: 200, width: 280, height: 46)
        let session = PillFloat.beginL2ExpandSession(
            l1Frame: l1, expandedHeight: 160, in: safe, margin: 4)
        // Production chrome path passes L1 barSize into resolveFrame even while L2 is open.
        let frame = PillFloat.resolveFrame(session: session, size: l1.size)
        XCTAssertEqual(frame.height, l1.height, accuracy: 0.001)
        XCTAssertEqual(frame.minY, l1.minY, accuracy: 0.001)
        XCTAssertEqual(frame.minX, l1.minX, accuracy: 0.001)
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
