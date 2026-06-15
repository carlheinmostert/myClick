import XCTest
import CoreGraphics
@testable import MyClick

/// The pure surface-derivation law (which Light Table surface the pill is on) + the render-gate contract.
final class PillSurfaceTests: XCTestCase {
    func test_notInspecting_isTheTableStrip() {
        XCTAssertEqual(PillSurface.lightTable(inspecting: false, zoom: 1, fitZoom: 1), .table)
        XCTAssertEqual(PillSurface.lightTable(inspecting: false, zoom: 4, fitZoom: 1), .table)
    }

    func test_inspectingAtOrUnderFit_isLoupeAtFit() {
        // The boundary is INCLUSIVE of fit: zoom == fitZoom is "at fit".
        XCTAssertEqual(PillSurface.lightTable(inspecting: true, zoom: 1, fitZoom: 1), .loupeAtFit)
        XCTAssertEqual(PillSurface.lightTable(inspecting: true, zoom: 0.8, fitZoom: 1), .loupeAtFit)
    }

    func test_inspectingAboveFit_isLoupeZoomed() {
        XCTAssertEqual(PillSurface.lightTable(inspecting: true, zoom: 1.001, fitZoom: 1), .loupeZoomed)
        XCTAssertEqual(PillSurface.lightTable(inspecting: true, zoom: 8, fitZoom: 1), .loupeZoomed)
    }

    func test_surfaceRawValues_areStableKeys() {
        // The raw values key the persisted dictionary; pin them so a rename can't silently orphan saved rests.
        XCTAssertEqual(PillSurface.viewfinder.rawValue, "viewfinder")
        XCTAssertEqual(PillSurface.table.rawValue, "table")
        XCTAssertEqual(PillSurface.loupeAtFit.rawValue, "loupeAtFit")
        XCTAssertEqual(PillSurface.loupeZoomed.rawValue, "loupeZoomed")
    }
}
