import XCTest
@testable import MyClick

/// Pure loupe drag policies + named-confirm copy: brush-vs-paging (build 1568 F6 / F3) and the C7
/// vertical-drag-is-inert contract (2026-07-26 — the filmstrip owns the set, the loupe owns the photo).
final class LoupeBrushGesturePolicyTests: XCTestCase {

    func testBrushArmed_removalBrushOnEditablePhoto() {
        // `removalAllowed: true` = the stills case. Motion media is covered by the stills-only tests below.
        XCTAssertTrue(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: false, dofOnThisPhoto: false,
            removeMode: true, removeBrushMode: true, removalAllowed: true))
        XCTAssertFalse(LoupeBrushGesturePolicy.pagingEnabled(brushArmed: true))
    }

    func testBrushArmed_dofBrushOnlyWhenDoFOnThisPhoto() {
        XCTAssertTrue(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: true, dofOnThisPhoto: true,
            removeMode: false, removeBrushMode: false, removalAllowed: true))
        // DoF brush mode on but this photo does not carry DoF — paging stays live.
        XCTAssertFalse(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: true, dofOnThisPhoto: false,
            removeMode: false, removeBrushMode: false, removalAllowed: true))
        XCTAssertTrue(LoupeBrushGesturePolicy.pagingEnabled(brushArmed: false))
    }

    func testBrushArmed_removeModeWithoutBrushDoesNotArm() {
        // Remove mode alone (brush not armed) must leave paging live — the sub-menu brush button arms it.
        XCTAssertFalse(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: false, dofOnThisPhoto: false,
            removeMode: true, removeBrushMode: false, removalAllowed: true))
    }

    func testBrushArmed_notEditableKeepsPaging() {
        XCTAssertFalse(LoupeBrushGesturePolicy.brushArmed(
            editable: false, dofBrushMode: false, dofOnThisPhoto: false,
            removeMode: true, removeBrushMode: true, removalAllowed: true))
    }

    // MARK: - stills-only person removal (founder decision 2026-07-26)

    func testBrushArmed_removalRefusedByMediaKindNeverArms() {
        // The filmstrip used to hardcode `editable: true` with no media test at all, so the erase brush mounted
        // on a Live Photo / video plate. With the gate refused, the removal arm can never claim the drag —
        // whatever the mode flags say — and paging stays live.
        XCTAssertFalse(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: false, dofOnThisPhoto: false,
            removeMode: true, removeBrushMode: true, removalAllowed: false))
        XCTAssertTrue(LoupeBrushGesturePolicy.pagingEnabled(brushArmed: false))
    }

    func testBrushArmed_refusedRemovalDoesNotDisarmTheFocusBrush() {
        // The gate is REMOVAL-only. A Live Photo may still carry a DoF refine brush, so `removalAllowed: false`
        // must not ride on `editable` and switch the focus tool off with it.
        XCTAssertTrue(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: true, dofOnThisPhoto: true,
            removeMode: true, removeBrushMode: true, removalAllowed: false))
    }

    // MARK: - C7 — the loupe's vertical decision swipe is switched OFF

    func testVerticalDragAtFit_isInert_northAndSouth() {
        // NORTH used to crypto-shred the inspected frame (4s undo window) and SOUTH used to advance the index.
        // Under the founder's set-vs-photo rule (2026-07-26) the filmstrip owns the SET and the loupe owns the
        // PHOTO, so BOTH directions now perform nothing at all — at any magnitude, well past the old 22%
        // commit threshold.
        for dy in [-40.0, -200.0, -900.0, 40.0, 200.0, 900.0] {
            XCTAssertEqual(LoupeFitDragPolicy.outcome(translation: CGSize(width: 0, height: dy)), .inert,
                           "a vertical drag of \(dy)pt at fit must decide nothing")
        }
    }

    func testNearVerticalDrag_doesNotTripThePageCommit() {
        // The dominance test is the guard that keeps a sloppy near-vertical flick out of the horizontal page
        // commit: while |dy| leads, the drag stays inert no matter how much sideways drift it carries.
        XCTAssertEqual(LoupeFitDragPolicy.outcome(translation: CGSize(width: 30, height: -200)), .inert)
        XCTAssertEqual(LoupeFitDragPolicy.outcome(translation: CGSize(width: -30, height: 200)), .inert)
        XCTAssertEqual(LoupeFitDragPolicy.outcome(translation: CGSize(width: 119, height: -120)), .inert)
    }

    func testHorizontalDragAtFit_stillPages() {
        // The way OUT and the way ON must survive: the horizontal loupe-slide is untouched by C7.
        XCTAssertEqual(LoupeFitDragPolicy.outcome(translation: CGSize(width: -140, height: 0)), .page)
        XCTAssertEqual(LoupeFitDragPolicy.outcome(translation: CGSize(width: 140, height: 0)), .page)
        // Sideways-dominant with vertical drift still pages.
        XCTAssertEqual(LoupeFitDragPolicy.outcome(translation: CGSize(width: -140, height: 40)), .page)
    }

    func testDiagonalTieAndZero_pageRatherThanInert() {
        // A perfect 45-degree tie (and the degenerate zero drag) keep the historic `abs(dy) > abs(dx)` bias
        // toward paging — the release then measures it against `slideCommitFraction` and usually springs back.
        XCTAssertEqual(LoupeFitDragPolicy.outcome(translation: CGSize(width: 100, height: 100)), .page)
        XCTAssertEqual(LoupeFitDragPolicy.outcome(translation: .zero), .page)
    }

    func testRemovalConfirmCopy_namesRecognisedPerson() {
        XCTAssertEqual(RemovalConfirmCopy.title(personName: "Lauren"),
                       "Remove Lauren from this photo?")
        XCTAssertEqual(RemovalConfirmCopy.title(personName: "  Mia  "),
                       "Remove Mia from this photo?")
    }

    func testRemovalConfirmCopy_fallsBackWhenNameless() {
        XCTAssertEqual(RemovalConfirmCopy.title(personName: nil), "Remove this person?")
        XCTAssertEqual(RemovalConfirmCopy.title(personName: ""), "Remove this person?")
        XCTAssertEqual(RemovalConfirmCopy.title(personName: "   "), "Remove this person?")
    }

    // MARK: - X54 arm-confirm ring cue (the named second-tap prompt that REPLACED the modal card)

    func testRemovalArmedCue_namesRecognisedPerson() {
        // The armed prompt carries the named confirm (build 1568 F3) through the arm-confirm ring, trimming space.
        XCTAssertEqual(RemovalConfirmCopy.armedCue(personName: "Lauren"), "Tap again to remove Lauren")
        XCTAssertEqual(RemovalConfirmCopy.armedCue(personName: "  Mia  "), "Tap again to remove Mia")
    }

    func testRemovalArmedCue_fallsBackWhenNameless() {
        XCTAssertEqual(RemovalConfirmCopy.armedCue(personName: nil), "Tap again to remove this person")
        XCTAssertEqual(RemovalConfirmCopy.armedCue(personName: ""), "Tap again to remove this person")
        XCTAssertEqual(RemovalConfirmCopy.armedCue(personName: "   "), "Tap again to remove this person")
    }

    func testRemovalArmTile_isGatedAction_withCountFreeNamedCue() {
        // The removal tile fed to the SHARED ActionTile ring is a gated `.action` (two-tap arm→confirm, never a
        // one-tap toggle) whose confirm cue is the count-free named prompt (no stray "0" from the counted path).
        let tool = PillTool(id: "loupe.removePerson", glyph: "person.slash.fill", label: "Remove",
                            kind: .action, requiresConfirm: true, isEnabled: { true },
                            confirmCuePrefix: RemovalConfirmCopy.armedCue(personName: "Ana"), activate: {})
        XCTAssertEqual(tool.kind, .action)
        XCTAssertTrue(tool.requiresConfirm)
        XCTAssertFalse(PillTapDispatch.activatesOnTap(kind: tool.kind))   // never removes on one tap
        XCTAssertEqual(tool.confirmCue, "Tap again to remove Ana")        // count-free: no trailing number
        // The pure gate arms on the first tap, fires on the second — exactly the develop / shred law.
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: true), .arm)
        XCTAssertEqual(ActionGate.tap(isArmed: true, isEnabled: true), .fire)
    }

    // MARK: - X32 floating-toolbar scrim vs plate brush

    func testDismissScrim_hiddenWhilePlateBrushArmed() {
        XCTAssertTrue(FloatingToolbarBrushChromePolicy.showsDismissScrim(
            branchOpen: true, isCollapsed: false, plateBrushArmed: false),
                       "open L2 without a brush still gets the dismiss scrim")
        XCTAssertFalse(FloatingToolbarBrushChromePolicy.showsDismissScrim(
            branchOpen: true, isCollapsed: false, plateBrushArmed: true),
                       "armed erase/DoF brush must not leave a full-glass scrim stealing plate strokes")
        XCTAssertFalse(FloatingToolbarBrushChromePolicy.showsDismissScrim(
            branchOpen: false, isCollapsed: false, plateBrushArmed: false))
        XCTAssertFalse(FloatingToolbarBrushChromePolicy.showsDismissScrim(
            branchOpen: true, isCollapsed: true, plateBrushArmed: false))
    }

    func testRetractBranchKeepingMode_onlyWhenBrushArmedAfterToggle() {
        XCTAssertTrue(FloatingToolbarBrushChromePolicy.shouldRetractBranchKeepingMode(
            plateBrushArmedAfterToggle: true),
                       "arming erase/refine from L2 retracts chrome without onBranchClose")
        XCTAssertFalse(FloatingToolbarBrushChromePolicy.shouldRetractBranchKeepingMode(
            plateBrushArmedAfterToggle: false),
                       "toggling other L2 controls (or disarming the brush) leaves L2 open")
    }

    func testStripPhotoFrame_portraitUsesFillLargerThanAperture() {
        // Portrait image in a portrait-ish strip aperture → aspect-fill. Height overflows; width matches aperture.
        let image = CGSize(width: 100, height: 200)
        let picture = CGSize(width: 308, height: 392)
        XCTAssertFalse(StripFaceProjection.usesFit(imageSize: image, picture: picture))
        let frame = StripFaceProjection.photoFrame(imageSize: image, picture: picture)
        XCTAssertEqual(frame.width, picture.width, accuracy: 0.001)
        XCTAssertGreaterThan(frame.height, picture.height)
    }

    func testStripPhotoFrame_landscapeUsesFitInsideAperture() {
        let image = CGSize(width: 400, height: 200)
        let picture = CGSize(width: 308, height: 392)
        XCTAssertTrue(StripFaceProjection.usesFit(imageSize: image, picture: picture))
        let frame = StripFaceProjection.photoFrame(imageSize: image, picture: picture)
        XCTAssertLessThanOrEqual(frame.width, picture.width + 0.001)
        XCTAssertLessThan(frame.height, picture.height)
    }
}
