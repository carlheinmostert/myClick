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
}
