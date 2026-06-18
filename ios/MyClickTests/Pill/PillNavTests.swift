import XCTest
@testable import MyClick

/// The pure drill-navigation model this wave adds: the depth gauge (`PillNavDepth`) and the per-surface
/// drill-OUT routing (`PillOutRoute`). Both are derived purely from `PillSurface`, so the bar's breadcrumb fill
/// and its out-handle behaviour can be pinned with no SwiftUI host.
final class PillNavTests: XCTestCase {

    // MARK: depth gauge

    func test_depth_fromEverySurface() {
        XCTAssertEqual(PillNavDepth.from(surface: .viewfinder), .camera)
        XCTAssertEqual(PillNavDepth.from(surface: .table), .table)
        XCTAssertEqual(PillNavDepth.from(surface: .loupeAtFit), .photo)
        XCTAssertEqual(PillNavDepth.from(surface: .loupeZoomed), .zoom)
    }

    func test_depth_rawValuesAreTheLadderOrder() {
        // The breadcrumb fills dots UP TO the current depth, so the raw values must be the monotonic ladder
        // camera(0) < table(1) < photo(2) < zoom(3).
        XCTAssertEqual(PillNavDepth.camera.rawValue, 0)
        XCTAssertEqual(PillNavDepth.table.rawValue, 1)
        XCTAssertEqual(PillNavDepth.photo.rawValue, 2)
        XCTAssertEqual(PillNavDepth.zoom.rawValue, 3)
        XCTAssertEqual(PillNavDepth.allCases.count, 4)
    }

    // MARK: out-handle routing

    func test_singleRoute_perSurface() {
        XCTAssertEqual(PillOutRoute.single(for: .viewfinder), .none)
        XCTAssertEqual(PillOutRoute.single(for: .table), .closeTable)
        XCTAssertEqual(PillOutRoute.single(for: .loupeAtFit), .loupeToStrip)
        XCTAssertEqual(PillOutRoute.single(for: .loupeZoomed), .loupeZoomToFit)
    }

    func test_outHandle_shownEverywhereButTheViewfinder() {
        // The viewfinder's leading slot is the drill-IN handle, so it has NO out handle; every Light Table
        // surface drills out.
        XCTAssertFalse(PillOutRoute.showsOutHandle(for: .viewfinder))
        XCTAssertTrue(PillOutRoute.showsOutHandle(for: .table))
        XCTAssertTrue(PillOutRoute.showsOutHandle(for: .loupeAtFit))
        XCTAssertTrue(PillOutRoute.showsOutHandle(for: .loupeZoomed))
    }

    func test_loupeZoomedRoute_staysInTheLoupe_doesNotExit() {
        // The zoomed single-press is zoom-to-fit (stay in the loupe), NOT an exit — the structural guarantee that
        // a zoomed drill-out steps back one rung (to fit) rather than two (out to the strip).
        XCTAssertEqual(PillOutRoute.single(for: .loupeZoomed), .loupeZoomToFit)
        XCTAssertNotEqual(PillOutRoute.single(for: .loupeZoomed), .loupeToStrip)
    }
}
