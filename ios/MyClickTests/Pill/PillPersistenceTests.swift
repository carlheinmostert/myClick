import XCTest
import CoreGraphics
@testable import MyClick

/// Per-surface AND per-orientation pill-rest persistence (item 13), through both the instance accessors and
/// the construction-free statics.
final class PillPersistenceTests: XCTestCase {
    private func suite() -> UserDefaults { UserDefaults(suiteName: "pill.\(UUID().uuidString)")! }

    func test_absentKey_fallsBackToDefaultRest() {
        let s = AppSettings(defaults: suite())
        for surface in PillSurface.allCases {
            for orientation in PillOrientation.allCases {
                XCTAssertEqual(s.pillRest(for: surface, orientation: orientation),
                               PillRest.defaultRest(for: surface))
            }
        }
    }

    func test_setRest_persistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        let rest = PillRest(anchorUnit: CGPoint(x: 1, y: 0.6), edge: .trailing)
        a.setPillRest(rest, for: .loupeZoomed, orientation: .portrait)
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.pillRest(for: .loupeZoomed, orientation: .portrait), rest)
    }

    func test_perSurfaceIsolation_writingOneDoesNotChangeAnother() {
        let d = suite()
        let s = AppSettings(defaults: d)
        let tableRest = PillRest(anchorUnit: CGPoint(x: 0, y: 0.2), edge: .leading)
        s.setPillRest(tableRest, for: .table, orientation: .portrait)
        // The loupe surface is untouched -> still its default.
        XCTAssertEqual(s.pillRest(for: .loupeZoomed, orientation: .portrait),
                       PillRest.defaultRest(for: .loupeZoomed))
        XCTAssertEqual(s.pillRest(for: .table, orientation: .portrait), tableRest)
    }

    func test_perOrientationIsolation_portraitAndLandscapeAreIndependent() {
        // Item 13: where the pill rests in portrait must not move it in landscape on the SAME surface.
        let d = suite()
        let s = AppSettings(defaults: d)
        let portraitRest = PillRest(anchorUnit: CGPoint(x: 1, y: 0.25), edge: .trailing)
        s.setPillRest(portraitRest, for: .table, orientation: .portrait)
        // Landscape on the same surface is untouched -> still its default.
        XCTAssertEqual(s.pillRest(for: .table, orientation: .landscape),
                       PillRest.defaultRest(for: .table))
        XCTAssertEqual(s.pillRest(for: .table, orientation: .portrait), portraitRest)
        // Set a distinct landscape rest; the portrait one stays put.
        let landscapeRest = PillRest(anchorUnit: CGPoint(x: 0, y: 0.5), edge: .leading)
        s.setPillRest(landscapeRest, for: .table, orientation: .landscape)
        XCTAssertEqual(s.pillRest(for: .table, orientation: .portrait), portraitRest)
        XCTAssertEqual(s.pillRest(for: .table, orientation: .landscape), landscapeRest)
    }

    func test_staticReaders_agreeWithInstanceAccessors() {
        // The Light Table reads/writes through the statics; the viewfinder through the instance. They must
        // see the same store.
        let d = suite()
        let rest = PillRest(anchorUnit: CGPoint(x: 1, y: 0.4), edge: .trailing)
        AppSettings.storedSetPillRest(rest, for: .table, orientation: .portrait, defaults: d)
        // The static reader sees it.
        XCTAssertEqual(AppSettings.storedPillRest(for: .table, orientation: .portrait, defaults: d), rest)
        // And an instance over the same store sees it too.
        let s = AppSettings(defaults: d)
        XCTAssertEqual(s.pillRest(for: .table, orientation: .portrait), rest)
    }

    func test_staticReader_absentSurface_fallsBackToDefault() {
        let d = suite()
        AppSettings.storedSetPillRest(PillRest(anchorUnit: .zero, edge: .leading),
                                      for: .table, orientation: .portrait, defaults: d)
        // A DIFFERENT surface with no stored entry -> its default, not the table's rest.
        XCTAssertEqual(AppSettings.storedPillRest(for: .loupeAtFit, orientation: .portrait, defaults: d),
                       PillRest.defaultRest(for: .loupeAtFit))
    }

    func test_staticReaders_perOrientationIsolation_portraitAndLandscapeAreIndependent() {
        // The Light Table + Stream surfaces persist a LANDSCAPE drag through the construction-free statics
        // (no `AppSettings` in hand), so the per-orientation independence must hold on the static path too:
        // dragging the pill in landscape must not disturb where it rests in portrait on the same surface.
        let d = suite()
        let portraitRest = PillRest(anchorUnit: CGPoint(x: 1, y: 0.25), edge: .trailing)
        AppSettings.storedSetPillRest(portraitRest, for: .table, orientation: .portrait, defaults: d)
        // Landscape on the same surface is still its default before any landscape drag.
        XCTAssertEqual(AppSettings.storedPillRest(for: .table, orientation: .landscape, defaults: d),
                       PillRest.defaultRest(for: .table))
        // Persist a distinct LANDSCAPE rest (the landscape drag); the portrait rest stays untouched.
        let landscapeRest = PillRest(anchorUnit: CGPoint(x: 0, y: 0.5), edge: .leading)
        AppSettings.storedSetPillRest(landscapeRest, for: .table, orientation: .landscape, defaults: d)
        XCTAssertEqual(AppSettings.storedPillRest(for: .table, orientation: .portrait, defaults: d), portraitRest)
        XCTAssertEqual(AppSettings.storedPillRest(for: .table, orientation: .landscape, defaults: d), landscapeRest)
    }

    func test_orientationFromSafeFrame_classifiesWiderAsLandscapeTallerAsPortrait() {
        // The host picks which orientation key to read/save by the device-true safe frame's SHAPE (never
        // UIDevice.orientation, which lies mid-transition). Pin the classification the persist path depends on.
        XCTAssertEqual(PillOrientation.from(safeFrame: CGRect(x: 0, y: 0, width: 390, height: 844)), .portrait)
        XCTAssertEqual(PillOrientation.from(safeFrame: CGRect(x: 0, y: 0, width: 844, height: 390)), .landscape)
        // A square frame reads as landscape (>=), and a degenerate frame defaults to portrait (primary).
        XCTAssertEqual(PillOrientation.from(safeFrame: CGRect(x: 0, y: 0, width: 500, height: 500)), .landscape)
        XCTAssertEqual(PillOrientation.from(safeFrame: .zero), .portrait)
    }

    func test_pillCollapsed_defaultsExpanded_andPersistsPerCollapseGroup() {
        let d = suite()
        let s = AppSettings(defaults: d)
        XCTAssertFalse(s.isPillCollapsed(for: .viewfinder))
        XCTAssertFalse(s.isPillCollapsed(for: .table))
        XCTAssertFalse(s.isPillCollapsed(for: .stream))

        s.setPillCollapsed(true, for: .viewfinder)
        XCTAssertTrue(s.isPillCollapsed(for: .viewfinder))
        // Light Table / Stream untouched.
        XCTAssertFalse(s.isPillCollapsed(for: .table))
        XCTAssertFalse(s.isPillCollapsed(for: .stream))

        // Loupe shares Light Table collapse memory.
        s.setPillCollapsed(true, for: .loupeAtFit)
        XCTAssertTrue(s.isPillCollapsed(for: .table))
        XCTAssertTrue(s.isPillCollapsed(for: .loupeZoomed))

        let b = AppSettings(defaults: d)
        XCTAssertTrue(b.isPillCollapsed(for: .viewfinder))
        XCTAssertTrue(b.isPillCollapsed(for: .table))
    }

    func test_storedPillCollapsed_staticsAgreeWithInstance() {
        let d = suite()
        AppSettings.storedSetPillCollapsed(true, for: .stream, defaults: d)
        XCTAssertTrue(AppSettings.storedIsPillCollapsed(for: .stream, defaults: d))
        XCTAssertFalse(AppSettings.storedIsPillCollapsed(for: .viewfinder, defaults: d))
        let s = AppSettings(defaults: d)
        XCTAssertTrue(s.isPillCollapsed(for: .stream))
    }
}
