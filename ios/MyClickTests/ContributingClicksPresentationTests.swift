import XCTest
@testable import MyClick

/// Covers the pure presentation behind the viewfinder's Clicks PILL + dropdown (Clicks UX wave 2): the
/// count, the 0-state, the rendered name list, and the founder-voice copy. The whole point of extracting
/// this struct is that the count on the pill and the rows in the dropdown can be pinned WITHOUT standing
/// up a camera or a SwiftUI view — they derive from the same contributing-Clicks union the old report
/// chip used.
final class ContributingClicksPresentationTests: XCTestCase {

    private func click(_ name: String) -> BackendRosterProvider.ClickRef {
        BackendRosterProvider.ClickRef(clickID: UUID(), name: name)
    }

    // MARK: - count

    func test_count_matchesNumberOfContributingClicks() {
        XCTAssertEqual(ContributingClicksPresentation([]).count, 0)
        XCTAssertEqual(ContributingClicksPresentation([click("My family")]).count, 1)
        XCTAssertEqual(ContributingClicksPresentation([click("My family"), click("Greenfield 3B")]).count, 2)
        XCTAssertEqual(
            ContributingClicksPresentation([click("A"), click("B"), click("C"), click("D")]).count, 4)
    }

    // MARK: - 0-state

    func test_isEmpty_trueOnlyWhenNoClicksContribute() {
        XCTAssertTrue(ContributingClicksPresentation([]).isEmpty)
        XCTAssertFalse(ContributingClicksPresentation([click("My family")]).isEmpty)
    }

    func test_emptyState_stillExposesTheManageRowAndAnHonestEmptyLine() {
        // The 0-state is the everyone-gets-blurred state: it must stay reachable (manage row) and legible
        // (a plain, non-alarming line), never just a blank panel.
        let p = ContributingClicksPresentation([])
        XCTAssertEqual(p.emptyStateLine, "No Clicks are recognising people here yet")
        XCTAssertEqual(p.manageRowTitle, "Manage all your Clicks")
        XCTAssertTrue(p.names.isEmpty)
    }

    // MARK: - names list (the dropdown rows)

    func test_names_preserveUnionOrderOneRowEach() {
        let p = ContributingClicksPresentation([click("My family"), click("Greenfield 3B"), click("Saturday football")])
        XCTAssertEqual(p.names, ["My family", "Greenfield 3B", "Saturday football"])
    }

    func test_clicks_passThroughUntouchedSoTheForEachKeysOnId() {
        let a = click("A"); let b = click("B")
        let p = ContributingClicksPresentation([a, b])
        XCTAssertEqual(p.clicks.map(\.id), [a.id, b.id])
    }

    // MARK: - founder-voice copy (one place, pinned)

    func test_copy_isStableFounderVoice() {
        let p = ContributingClicksPresentation([click("My family")])
        XCTAssertEqual(p.header, "Recognising here")
        XCTAssertEqual(p.footer, "Their people stay visible. Everyone else is blurred.")
    }

    // MARK: - accessibility label tracks the count (incl. singular/plural and the 0-state)

    func test_pillAccessibilityLabel_singularPluralAndEmpty() {
        XCTAssertEqual(ContributingClicksPresentation([]).pillAccessibilityLabel,
                       "No Clicks recognising people here. Everyone is blurred.")
        XCTAssertEqual(ContributingClicksPresentation([click("My family")]).pillAccessibilityLabel,
                       "1 Click recognising people here.")
        XCTAssertEqual(ContributingClicksPresentation([click("A"), click("B")]).pillAccessibilityLabel,
                       "2 Clicks recognising people here.")
    }
}
