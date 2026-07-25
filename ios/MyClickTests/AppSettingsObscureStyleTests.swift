import XCTest
@testable import MyClick

final class AppSettingsObscureStyleTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "AppSettingsObscureStyleTests")
        defaults.removePersistentDomain(forName: "AppSettingsObscureStyleTests")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "AppSettingsObscureStyleTests")
        super.tearDown()
    }

    /// An absent key seeds the FACTORY default (painterly watercolor) — never a nil, never legacy Gaussian.
    func test_absentKey_seedsFactoryDefault() {
        XCTAssertEqual(AppSettings(defaults: defaults).obscureStyle, .painterly(.watercolor))
        XCTAssertEqual(AppSettings.storedObscureStyle(defaults: defaults), .painterly(.watercolor))
    }

    /// MIGRATION SAFETY: a user who already picked a style (e.g. mosaic square, the old factory default)
    /// KEEPS it — the new watercolor factory default only affects fresh installs / absent-preference reads,
    /// never overwrites an existing persisted token.
    func test_existingStoredStyle_isNotOverwrittenByNewFactoryDefault() {
        defaults.set("mosaic.square", forKey: "obscureStyle")
        XCTAssertEqual(AppSettings(defaults: defaults).obscureStyle, .mosaic(.square))
        XCTAssertEqual(AppSettings.storedObscureStyle(defaults: defaults), .mosaic(.square))
    }

    /// Setting the style persists its token; a fresh instance and the static reader both see it.
    func test_set_persists_andReadsBack() {
        let settings = AppSettings(defaults: defaults)
        settings.obscureStyle = .painterly(.watercolor)
        XCTAssertEqual(defaults.string(forKey: "obscureStyle"), "painterly.watercolor")
        XCTAssertEqual(AppSettings(defaults: defaults).obscureStyle, .painterly(.watercolor))
        XCTAssertEqual(AppSettings.storedObscureStyle(defaults: defaults), .painterly(.watercolor))
    }

    /// A stored legacy/garbage token falls back to the factory default (Gaussian is unselectable —
    /// a device that somehow persisted it can never resurrect it).
    func test_unknownOrLegacyStoredToken_fallsBackToFactoryDefault() {
        defaults.set("gaussian", forKey: "obscureStyle")
        XCTAssertEqual(AppSettings(defaults: defaults).obscureStyle, .painterly(.watercolor))
        defaults.set("not.a.style", forKey: "obscureStyle")
        XCTAssertEqual(AppSettings.storedObscureStyle(defaults: defaults), .painterly(.watercolor))
    }
}
