import XCTest
@testable import MyClick

/// The pure drill-navigation model: the depth gauge (`PillNavDepth`, three rungs since F15 dropped `camera`) and
/// the per-surface drill-OUT routing (`PillOutRoute`, loupe-only since F16 removed the strip's power handle).
/// Both are derived purely from `PillSurface`, so the bar's depth and its out-handle behaviour can be pinned with
/// no SwiftUI host.
final class PillNavTests: XCTestCase {

    // MARK: depth gauge

    func test_depth_fromEverySurface() {
        // The `camera` rung was dropped in F15: the viewfinder + Stream surfaces (which carry no drill-ladder nav)
        // map to the shallowest remaining rung, `.table`, as an unused placeholder.
        XCTAssertEqual(PillNavDepth.from(surface: .viewfinder), .table)
        XCTAssertEqual(PillNavDepth.from(surface: .table), .table)
        XCTAssertEqual(PillNavDepth.from(surface: .loupeAtFit), .photo)
        XCTAssertEqual(PillNavDepth.from(surface: .loupeZoomed), .zoom)
    }

    func test_depth_rawValuesAreTheLadderOrder() {
        // The three-step ladder (F15 dropped the `camera` rung): the raw values must be the monotonic ladder
        // table(0) < photo(1) < zoom(2).
        XCTAssertEqual(PillNavDepth.table.rawValue, 0)
        XCTAssertEqual(PillNavDepth.photo.rawValue, 1)
        XCTAssertEqual(PillNavDepth.zoom.rawValue, 2)
        XCTAssertEqual(PillNavDepth.allCases.count, 3)
    }

    // MARK: out-handle routing

    func test_singleRoute_perSurface() {
        // F16 removed the strip's power out handle — the surface tabs are the way out now, so `.table` no longer
        // routes anywhere from the bar (`.none`). The out handle survives only at the loupe rungs.
        XCTAssertEqual(PillOutRoute.single(for: .viewfinder), .none)
        XCTAssertEqual(PillOutRoute.single(for: .table), .none)
        XCTAssertEqual(PillOutRoute.single(for: .loupeAtFit), .loupeToStrip)
        XCTAssertEqual(PillOutRoute.single(for: .loupeZoomed), .loupeToStrip)
    }

    func test_outHandle_shownOnlyOnTheLoupe() {
        // The out handle mounts only on the loupe rungs now: the viewfinder never had one, and F16 removed the
        // strip's power out handle (the left/right surface tabs are the way in and out of the Light Table).
        XCTAssertFalse(PillOutRoute.showsOutHandle(for: .viewfinder))
        XCTAssertFalse(PillOutRoute.showsOutHandle(for: .table))
        XCTAssertTrue(PillOutRoute.showsOutHandle(for: .loupeAtFit))
        XCTAssertTrue(PillOutRoute.showsOutHandle(for: .loupeZoomed))
    }

    func test_loupeZoomedRoute_exitsTheLoupe_K33() {
        // K33 — the zoomed single-press is now the whole-loupe DISMISS, same as at fit: the old zoom-to-fit
        // route is retired (double-tap toggles fit <-> zoom per K32; pinch owns finer zoom). The structural
        // guarantee is that the loupe stays EXITABLE at any zoom via the bar's out handle.
        XCTAssertEqual(PillOutRoute.single(for: .loupeZoomed), .loupeToStrip)
    }
}
