// MyClickTests/VersionHistory/VersionHistoryUnreadDotTests.swift
import XCTest
@testable import MyClick

/// The Settings "What's New" unread-dot logic and the AppSettings persistence that backs it.
final class VersionHistoryUnreadDotTests: XCTestCase {

    private func suite() -> UserDefaults { UserDefaults(suiteName: "test.\(UUID().uuidString)")! }

    private func entry(_ version: String) -> ReleaseEntry {
        ReleaseEntry(version: version, build: 100, date: "2026-07-01", sha: nil,
                     channel: .testflight, significance: .minor, headline: nil,
                     new: ["x"], fixed: [])
    }

    // MARK: - AppSettings persistence

    func test_lastSeenReleaseVersion_defaultsNil_thenPersists() {
        let d = suite()
        let a = AppSettings(defaults: d)
        XCTAssertNil(a.lastSeenReleaseVersion, "fresh install has never seen a release")
        a.lastSeenReleaseVersion = "0.3"
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.lastSeenReleaseVersion, "0.3", "the last-seen version survives relaunch")
    }

    // MARK: - Unread-dot decision

    func test_dot_shows_onFreshInstall() {
        let vh = VersionHistory(entries: [entry("0.3")])
        XCTAssertTrue(vh.hasUnseenRelease(lastSeen: nil))
    }

    func test_dot_clears_whenLatestSeen() {
        let vh = VersionHistory(entries: [entry("0.3"), entry("0.2")])
        XCTAssertFalse(vh.hasUnseenRelease(lastSeen: "0.3"))
    }

    func test_dot_shows_whenOnlyOlderSeen() {
        let vh = VersionHistory(entries: [entry("0.3"), entry("0.2")])
        XCTAssertTrue(vh.hasUnseenRelease(lastSeen: "0.2"))
    }

    func test_dot_hidden_whenNoReleases() {
        let vh = VersionHistory(entries: [])
        XCTAssertFalse(vh.hasUnseenRelease(lastSeen: nil))
    }
}
