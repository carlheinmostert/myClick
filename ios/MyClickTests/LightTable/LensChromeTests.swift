import XCTest
@testable import MyClick

/// Pins the chip-polish package's pure presentation (2026-07-08): the corner lens label ("Lens: As Taken"
/// vs "Lens: <Click>", underline + popover only on As Taken), the contributing-Clicks resolution behind the
/// As Taken popover, and the two-section destination chip's state->section-fill mapping (all state in
/// section backgrounds: subtle brightened fill + eye = active lens — the loud lens signal is ON THE PHOTO,
/// see LensLookTreatmentTests — red = armed live, neutral otherwise).
final class LensChromeTests: XCTestCase {

    // MARK: - LensCornerLabel — As Taken vs lens name

    func test_label_default_isAsTaken_underlined_andOpensPopover() {
        let label = LensCornerLabel(activeLensName: nil)
        XCTAssertEqual(label.value, "As Taken")
        XCTAssertTrue(label.isAsTaken)
        XCTAssertTrue(label.underlinesValue, "the As Taken value carries the subtle solid underline")
        XCTAssertTrue(label.opensContextPopover, "only the As Taken label opens the context popover")
    }

    func test_label_activeLens_namesTheClick_noUnderline_noPopover() {
        let label = LensCornerLabel(activeLensName: "Greenfield 3B")
        XCTAssertEqual(label.value, "Greenfield 3B")
        XCTAssertFalse(label.isAsTaken)
        XCTAssertFalse(label.underlinesValue, "an active lens name is plain — no underline")
        XCTAssertFalse(label.opensContextPopover, "no popover on the active-lens label")
    }

    func test_label_prefix_isStable() {
        XCTAssertEqual(LensCornerLabel.prefix, "Lens:")
        XCTAssertEqual(LensCornerLabel.asTakenValue, "As Taken")
    }

    // MARK: - ContributingClicksContext — the As Taken popover content

    func test_context_resolvesNamesLocally_inOrder() {
        let a = UUID(), b = UUID()
        let names = [a: "My family", b: "Greenfield 3B"]
        let ctx = ContributingClicksContext(contributingClickIDs: [a, b],
                                            resolveName: { names[$0] ?? "?" })
        XCTAssertEqual(ctx.names, ["My family", "Greenfield 3B"])
        XCTAssertFalse(ctx.isEmpty)
    }

    func test_context_singleImportClick_listsJustThatClick() {
        // Mode B: the import Click is the single contributing Click.
        let importClick = UUID()
        let ctx = ContributingClicksContext(contributingClickIDs: [importClick],
                                            resolveName: { _ in "School Marketing" })
        XCTAssertEqual(ctx.names, ["School Marketing"])
    }

    func test_context_empty_saysSoPlainly() {
        let ctx = ContributingClicksContext(contributingClickIDs: [], resolveName: { _ in "?" })
        XCTAssertTrue(ctx.isEmpty)
        XCTAssertEqual(ContributingClicksContext.emptyLine,
                       "No Click context recorded for this photo.")
    }

    // MARK: - DestinationChipState — all state in section backgrounds

    func test_chipState_inert_bothSectionsNeutral_noEye() {
        let s = DestinationChipState(lensActive: false, armed: false)
        XCTAssertEqual(s.lensSectionFill, .neutral)
        XCTAssertEqual(s.liveSectionFill, .neutral)
        XCTAssertFalse(s.showsEyeGlyph)
    }

    func test_chipState_activeLens_subtleBrightOnLensSection_withEye() {
        let s = DestinationChipState(lensActive: true, armed: false)
        XCTAssertEqual(s.lensSectionFill, .lensBright,
                       "active lens = eye + subtle brightened fill — glass-on-chip superseded 2026-07-08")
        XCTAssertEqual(s.liveSectionFill, .neutral, "lens never touches the LIVE section")
        XCTAssertTrue(s.showsEyeGlyph)
    }

    func test_chipState_armed_redOnLiveSectionOnly() {
        let s = DestinationChipState(lensActive: false, armed: true)
        XCTAssertEqual(s.liveSectionFill, .liveRed)
        XCTAssertEqual(s.lensSectionFill, .neutral, "arming never touches the lens section")
        XCTAssertFalse(s.showsEyeGlyph)
    }

    func test_chipState_independent_bothCanBeOnAtOnce() {
        let s = DestinationChipState(lensActive: true, armed: true)
        XCTAssertEqual(s.lensSectionFill, .lensBright)
        XCTAssertEqual(s.liveSectionFill, .liveRed)
    }
}
