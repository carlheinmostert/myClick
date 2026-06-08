// MyClickTests/AppSettingsTests.swift
import XCTest
@testable import MyClick
#if MYCLICK_DEVELOPER
import RecognitionKit
#endif

final class AppSettingsTests: XCTestCase {
    private func suite() -> UserDefaults {
        let d = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        return d
    }

    // Review standardises on Exposé (issue #71): the next-card-style setting was removed, so the
    // value is fixed rather than stored/selectable.
    func test_cardAdvanceStyleIsAlwaysExpose() {
        XCTAssertEqual(AppSettings(defaults: suite()).cardAdvanceStyle, .expose)
    }

    func test_shutterLatencyDefaultsOff() {
        XCTAssertFalse(AppSettings(defaults: suite()).showShutterLatency)
    }

    func test_shutterLatencyPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.showShutterLatency = true
        let b = AppSettings(defaults: d)
        XCTAssertTrue(b.showShutterLatency)
    }

    // The camera diagnostic gets its own toggle (issue #102), independent of the capture-quality readout.
    func test_cameraDiagnosticDefaultsOff() {
        XCTAssertFalse(AppSettings(defaults: suite()).showCameraDiagnostic)
    }

    func test_cameraDiagnosticPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.showCameraDiagnostic = true
        let b = AppSettings(defaults: d)
        XCTAssertTrue(b.showCameraDiagnostic)
    }

    // The capture threshold seeds from its 0.5 default on first run (an absent key must NOT read back as
    // 0.0, which would mean "capture every frame"). Not dev-gated: EnrolmentModel reads it in all builds.
    func test_captureThresholdDefaultsToConstant() {
        let s = AppSettings(defaults: suite())
        XCTAssertEqual(s.captureThreshold, AppSettings.captureThresholdDefault, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.captureThresholdDefault, 0.5, accuracy: 1e-9)
    }

    func test_captureThresholdPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.captureThreshold = 0.62
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.captureThreshold, 0.62, accuracy: 1e-9)
    }

    #if MYCLICK_DEVELOPER
    // The dev-only threshold override seeds from the calibrated constant on first run (an absent key must
    // NOT read back as 0.0, which would be a nonsense threshold), and `effectiveMatchThreshold` mirrors it.
    func test_matchThresholdOverrideDefaultsToConstant() {
        let s = AppSettings(defaults: suite())
        XCTAssertEqual(s.matchThresholdOverride, Matcher.defaultThreshold, accuracy: 1e-9)
        XCTAssertEqual(s.effectiveMatchThreshold, Matcher.defaultThreshold, accuracy: 1e-9)
    }

    func test_matchThresholdOverridePersistsAndStaticReaderMatches() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.matchThresholdOverride = 0.55
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.matchThresholdOverride, 0.55, accuracy: 1e-9)
        // The construction-time static reader sees the same persisted value the instance does.
        XCTAssertEqual(AppSettings.storedEffectiveMatchThreshold(defaults: d), 0.55, accuracy: 1e-9)
    }

    func test_storedEffectiveMatchThresholdDefaultsToConstantWhenUnset() {
        XCTAssertEqual(AppSettings.storedEffectiveMatchThreshold(defaults: suite()),
                       Matcher.defaultThreshold, accuracy: 1e-9)
    }

    // The dev-only tiled-detector floor override (#130 / closing #51) seeds from the calibrated 0.06
    // constant on first run (an absent key must NOT read back as 0.0, which would accept every in-tile
    // detection). Symmetric to the match-threshold override.
    func test_minFaceRatioOverrideDefaultsToConstant() {
        let s = AppSettings(defaults: suite())
        XCTAssertEqual(s.minFaceRatioOverride, TiledFaceDetector.defaultMinFaceRatioInTile, accuracy: 1e-9)
        XCTAssertEqual(TiledFaceDetector.defaultMinFaceRatioInTile, 0.06, accuracy: 1e-9)
    }

    func test_minFaceRatioOverridePersistsAndStaticReaderMatches() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.minFaceRatioOverride = 0.09
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.minFaceRatioOverride, 0.09, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.storedEffectiveMinFaceRatio(defaults: d), 0.09, accuracy: 1e-9)
    }

    func test_storedEffectiveMinFaceRatioDefaultsToConstantWhenUnset() {
        XCTAssertEqual(AppSettings.storedEffectiveMinFaceRatio(defaults: suite()),
                       TiledFaceDetector.defaultMinFaceRatioInTile, accuracy: 1e-9)
    }
    #endif
}
