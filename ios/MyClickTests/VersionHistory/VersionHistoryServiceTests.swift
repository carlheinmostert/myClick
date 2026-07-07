// MyClickTests/VersionHistory/VersionHistoryServiceTests.swift
import XCTest
@testable import MyClick

final class VersionHistoryServiceTests: XCTestCase {

    private func entry(_ version: String,
                       build: Int = 100,
                       significance: Significance = .minor,
                       channel: Channel = .testflight) -> ReleaseEntry {
        ReleaseEntry(version: version, build: build, date: "2026-07-01", sha: nil,
                     channel: channel, significance: significance, headline: nil,
                     new: ["something"], fixed: [])
    }

    // MARK: - Loading the seeded ledger from the real app bundle

    func test_loadsSeededLedger_fromBundle_latestIs01() {
        let vh = VersionHistory()
        XCTAssertFalse(vh.entries.isEmpty, "releases.json should load from the app bundle")
        XCTAssertEqual(vh.latest?.version, "0.1")
        XCTAssertEqual(vh.latest?.significance, .major)
        XCTAssertEqual(vh.latest?.channel, .closedBeta)
    }

    func test_entries_sortedNewestFirst_defensively() {
        let vh = VersionHistory(entries: [entry("0.1"), entry("1.0"), entry("0.3")])
        XCTAssertEqual(vh.entries.map(\.version), ["1.0", "0.3", "0.1"])
        XCTAssertEqual(vh.latest?.version, "1.0")
    }

    // MARK: - Pending (dev-only)

    func test_pending_nil_withoutDeveloperFlag() {
        let vh = VersionHistory(entries: [entry("0.1")],
                                isDeveloperBuild: false,
                                pending: PendingSection(sinceVersion: "0.1", new: ["x"], fixed: []))
        XCTAssertNil(vh.pending)
    }

    func test_pending_present_whenDeveloperAndNonEmpty() {
        let section = PendingSection(sinceVersion: "0.1", new: ["A new thing."], fixed: ["A fix."])
        let vh = VersionHistory(entries: [entry("0.1")], isDeveloperBuild: true, pending: section)
        XCTAssertEqual(vh.pending, section)
    }

    func test_pending_nil_whenEmpty_evenUnderDeveloperFlag() {
        let vh = VersionHistory(entries: [entry("0.1")],
                                isDeveloperBuild: true,
                                pending: PendingSection(sinceVersion: "0.1", new: [], fixed: []))
        XCTAssertNil(vh.pending)
    }

    // MARK: - Launch announcement decision

    func test_announcement_major_whenLatestIsMajor_andUnseen() {
        let vh = VersionHistory(entries: [entry("0.3", significance: .major)])
        XCTAssertEqual(vh.announcement(lastSeen: nil), .major(vh.latest!))
    }

    func test_announcement_minor_whenLatestIsMinor_andUnseen() {
        let vh = VersionHistory(entries: [entry("0.3", significance: .minor)])
        XCTAssertEqual(vh.announcement(lastSeen: nil), .minor(vh.latest!))
    }

    func test_announcement_nil_whenLatestAlreadySeen() {
        let vh = VersionHistory(entries: [entry("0.3", significance: .major)])
        XCTAssertNil(vh.announcement(lastSeen: "0.3"))
    }

    func test_announcement_nil_whenNoReleases() {
        let vh = VersionHistory(entries: [])
        XCTAssertNil(vh.announcement(lastSeen: nil))
    }
}
