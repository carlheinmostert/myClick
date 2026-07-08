// MyClickTests/VersionHistory/VersionHistoryViewModelTests.swift
import XCTest
@testable import MyClick

final class VersionHistoryViewModelTests: XCTestCase {

    private func entry(_ version: String, build: Int = 100) -> ReleaseEntry {
        ReleaseEntry(version: version, build: build, date: "2026-07-01", sha: nil,
                     channel: .testflight, significance: .minor, headline: nil,
                     new: ["a new thing"], fixed: ["a fix"])
    }

    func test_defaultExpansion_latestOpen_olderCollapsed() {
        let history = VersionHistory(entries: [entry("0.3"), entry("0.2"), entry("0.1")],
                                     isDeveloperBuild: false)
        let vm = VersionHistoryViewModel(history: history)
        XCTAssertTrue(vm.isExpanded("0.3"), "the latest release opens by default")
        XCTAssertFalse(vm.isExpanded("0.2"))
        XCTAssertFalse(vm.isExpanded("0.1"))
    }

    func test_toggle_collapsesAndExpands() {
        let history = VersionHistory(entries: [entry("0.3"), entry("0.2")], isDeveloperBuild: false)
        let vm = VersionHistoryViewModel(history: history)
        vm.toggle("0.3")
        XCTAssertFalse(vm.isExpanded("0.3"))
        vm.toggle("0.2")
        XCTAssertTrue(vm.isExpanded("0.2"))
    }

    func test_pending_shownAndOpen_onlyUnderDeveloperFlag() {
        let section = PendingSection(sinceVersion: "0.3", new: ["Coming soon."], fixed: [])

        let dev = VersionHistoryViewModel(history:
            VersionHistory(entries: [entry("0.3")], isDeveloperBuild: true, pending: section))
        XCTAssertNotNil(dev.pending)
        XCTAssertTrue(dev.isExpanded(VersionHistoryViewModel.pendingID), "pending card opens by default")

        let publicBuild = VersionHistoryViewModel(history:
            VersionHistory(entries: [entry("0.3")], isDeveloperBuild: false, pending: section))
        XCTAssertNil(publicBuild.pending)
        XCTAssertFalse(publicBuild.isExpanded(VersionHistoryViewModel.pendingID))
    }

    func test_emptyState_whenNoEntriesAndNoPending() {
        let vm = VersionHistoryViewModel(history: VersionHistory(entries: [], isDeveloperBuild: false))
        XCTAssertTrue(vm.isEmpty)
    }

    func test_notEmpty_whenOnlyPendingPresent() {
        let section = PendingSection(sinceVersion: "0.1", new: ["x"], fixed: [])
        let vm = VersionHistoryViewModel(history:
            VersionHistory(entries: [], isDeveloperBuild: true, pending: section))
        XCTAssertFalse(vm.isEmpty, "a dev build with a pending card is not the empty state")
    }
}
