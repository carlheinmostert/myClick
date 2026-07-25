import XCTest
@testable import MyClick

/// Pure loupe brush-vs-paging policy + named-confirm copy (build 1568 F6 / F3).
final class LoupeBrushGesturePolicyTests: XCTestCase {

    func testBrushArmed_removalBrushOnEditablePhoto() {
        XCTAssertTrue(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: false, dofOnThisPhoto: false,
            removeMode: true, removeBrushMode: true))
        XCTAssertFalse(LoupeBrushGesturePolicy.pagingEnabled(brushArmed: true))
    }

    func testBrushArmed_dofBrushOnlyWhenDoFOnThisPhoto() {
        XCTAssertTrue(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: true, dofOnThisPhoto: true,
            removeMode: false, removeBrushMode: false))
        // DoF brush mode on but this photo does not carry DoF — paging stays live.
        XCTAssertFalse(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: true, dofOnThisPhoto: false,
            removeMode: false, removeBrushMode: false))
        XCTAssertTrue(LoupeBrushGesturePolicy.pagingEnabled(brushArmed: false))
    }

    func testBrushArmed_removeModeWithoutBrushDoesNotArm() {
        // Remove mode alone (brush not armed) must leave paging live — the sub-menu brush button arms it.
        XCTAssertFalse(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: false, dofOnThisPhoto: false,
            removeMode: true, removeBrushMode: false))
    }

    func testBrushArmed_notEditableKeepsPaging() {
        XCTAssertFalse(LoupeBrushGesturePolicy.brushArmed(
            editable: false, dofBrushMode: false, dofOnThisPhoto: false,
            removeMode: true, removeBrushMode: true))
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
