import XCTest
import CoreGraphics
@testable import MyClick

/// Per-surface pill-rest persistence, through both the instance accessors and the construction-free statics.
final class PillPersistenceTests: XCTestCase {
    private func suite() -> UserDefaults { UserDefaults(suiteName: "pill.\(UUID().uuidString)")! }

    func test_absentKey_fallsBackToDefaultRest() {
        let s = AppSettings(defaults: suite())
        for surface in PillSurface.allCases {
            XCTAssertEqual(s.pillRest(for: surface), PillRest.defaultRest(for: surface))
        }
    }

    func test_setRest_persistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        let rest = PillRest(anchorUnit: CGPoint(x: 1, y: 0.6), edge: .trailing)
        a.setPillRest(rest, for: .loupeZoomed)
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.pillRest(for: .loupeZoomed), rest)
    }

    func test_perSurfaceIsolation_writingOneDoesNotChangeAnother() {
        let d = suite()
        let s = AppSettings(defaults: d)
        let tableRest = PillRest(anchorUnit: CGPoint(x: 0, y: 0.2), edge: .leading)
        s.setPillRest(tableRest, for: .table)
        // The loupe surface is untouched -> still its default.
        XCTAssertEqual(s.pillRest(for: .loupeZoomed), PillRest.defaultRest(for: .loupeZoomed))
        XCTAssertEqual(s.pillRest(for: .table), tableRest)
    }

    func test_staticReaders_agreeWithInstanceAccessors() {
        // The Light Table reads/writes through the statics; the viewfinder through the instance. They must
        // see the same store.
        let d = suite()
        let rest = PillRest(anchorUnit: CGPoint(x: 1, y: 0.4), edge: .trailing)
        AppSettings.storedSetPillRest(rest, for: .table, defaults: d)
        // The static reader sees it.
        XCTAssertEqual(AppSettings.storedPillRest(for: .table, defaults: d), rest)
        // And an instance over the same store sees it too.
        let s = AppSettings(defaults: d)
        XCTAssertEqual(s.pillRest(for: .table), rest)
    }

    func test_staticReader_absentSurface_fallsBackToDefault() {
        let d = suite()
        AppSettings.storedSetPillRest(PillRest(anchorUnit: .zero, edge: .leading), for: .table, defaults: d)
        // A DIFFERENT surface with no stored entry -> its default, not the table's rest.
        XCTAssertEqual(AppSettings.storedPillRest(for: .loupeAtFit, defaults: d),
                       PillRest.defaultRest(for: .loupeAtFit))
    }
}
