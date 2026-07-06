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

    func test_singleRoute_perSurface_K36_noOutHandleAnywhere() {
        // K36 — the loupe's back-chevron out handle is removed (double-tap dismisses to the strip now). NO
        // surface mounts an out handle: every surface routes `.none`.
        XCTAssertEqual(PillOutRoute.single(for: .viewfinder), .none)
        XCTAssertEqual(PillOutRoute.single(for: .table), .none)
        XCTAssertEqual(PillOutRoute.single(for: .loupeAtFit), .none)
        XCTAssertEqual(PillOutRoute.single(for: .loupeZoomed), .none)
    }

    func test_outHandle_shownNowhere_K36() {
        // K36 — no surface shows an out handle any more (the loupe exits via double-tap / pinch-out floor).
        XCTAssertFalse(PillOutRoute.showsOutHandle(for: .viewfinder))
        XCTAssertFalse(PillOutRoute.showsOutHandle(for: .table))
        XCTAssertFalse(PillOutRoute.showsOutHandle(for: .loupeAtFit))
        XCTAssertFalse(PillOutRoute.showsOutHandle(for: .loupeZoomed))
    }
}
