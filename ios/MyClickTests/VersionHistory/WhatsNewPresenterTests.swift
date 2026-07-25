// MyClickTests/VersionHistory/WhatsNewPresenterTests.swift
import XCTest
@testable import MyClick

@MainActor
final class WhatsNewPresenterTests: XCTestCase {

    private func suite() -> UserDefaults { UserDefaults(suiteName: "test.\(UUID().uuidString)")! }

    private func entry(_ version: String,
                       build: Int = 100,
                       significance: Significance) -> ReleaseEntry {
        ReleaseEntry(version: version, build: build, date: "2026-07-01", sha: nil,
                     channel: .testflight, significance: significance, headline: "A headline",
                     new: ["A new thing."], fixed: [])
    }

    private func presenter(entries: [ReleaseEntry], lastSeen: String?) -> (WhatsNewPresenter, AppSettings) {
        let settings = AppSettings(defaults: suite())
        settings.lastSeenReleaseVersion = lastSeen
        let history = VersionHistory(entries: entries)
        return (WhatsNewPresenter(history: history, settings: settings), settings)
    }

    func test_major_unseen_presentsModal() {
        let (p, _) = presenter(entries: [entry("0.3", significance: .major)], lastSeen: nil)
        p.evaluate()
        XCTAssertEqual(p.surface, .modal(p.history.latest!))
    }

    func test_minor_unseen_presentsToast() {
        let (p, _) = presenter(entries: [entry("0.3", significance: .minor)], lastSeen: nil)
        p.evaluate()
        XCTAssertEqual(p.surface, .toast(p.history.latest!))
    }

    func test_sameVersionSeen_presentsNothing() {
        let (p, _) = presenter(entries: [entry("0.3", significance: .major)], lastSeen: "0.3")
        p.evaluate()
        XCTAssertNil(p.surface)
    }

    func test_buildOnlyChange_presentsNothing() {
        // Same marketing version, higher build — a rebuild, not a new release. Must NOT nag.
        let (p, _) = presenter(entries: [entry("0.3", build: 999, significance: .major)], lastSeen: "0.3")
        p.evaluate()
        XCTAssertNil(p.surface)
    }

    func test_acknowledge_stampsLastSeen_andClears() {
        let (p, settings) = presenter(entries: [entry("0.3", significance: .major)], lastSeen: nil)
        p.evaluate()
        XCTAssertNotNil(p.surface)
        p.acknowledge()
        XCTAssertNil(p.surface)
        XCTAssertEqual(settings.lastSeenReleaseVersion, "0.3")
    }

    func test_evaluate_isIdempotent_doesNotRecompute() {
        let (p, settings) = presenter(entries: [entry("0.3", significance: .minor)], lastSeen: nil)
        p.evaluate()
        // Simulate the version being seen elsewhere; a second evaluate must not resurrect a new surface.
        settings.lastSeenReleaseVersion = "0.3"
        p.evaluate()
        XCTAssertEqual(p.surface, .toast(p.history.latest!), "an already-shown surface is not recomputed")
    }
}
