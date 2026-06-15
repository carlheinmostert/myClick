// MyClickTests/AppSettingsTests.swift
import XCTest
@testable import MyClick

final class AppSettingsTests: XCTestCase {
    private func suite() -> UserDefaults {
        let d = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        return d
    }

    func test_defaultsToDeck() {
        XCTAssertEqual(AppSettings(defaults: suite()).cardAdvanceStyle, .deck)
    }

    func test_persistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.cardAdvanceStyle = .expose
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.cardAdvanceStyle, .expose)
    }

    func test_micDefaultsToMuted() {
        // A fresh install must never seize the audio channel: muted by default.
        XCTAssertFalse(AppSettings(defaults: suite()).micEnabled)
    }

    func test_micPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.micEnabled = true
        let b = AppSettings(defaults: d)
        XCTAssertTrue(b.micEnabled)
    }
}
