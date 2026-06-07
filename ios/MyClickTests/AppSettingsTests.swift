// MyClickTests/AppSettingsTests.swift
import XCTest
@testable import MyClick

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
}
