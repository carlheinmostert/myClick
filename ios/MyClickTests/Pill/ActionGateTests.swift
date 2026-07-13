import XCTest
@testable import MyClick

/// THE ARM-CONFIRM GATE — the pure transition law behind a tool-card ACTION tile (develop-all / delete-all),
/// plus the tap-dispatch destructive guard and the `PillTool` confirm-cue assembly. This REPLACES the retired
/// hold-to-commit ring law (`HoldCommit`) with the two-tap arm -> confirm gate (`ActionGate`).
final class ActionGateTests: XCTestCase {

    // MARK: the tap-dispatch destructive guard

    func test_tapNeverActivatesAction_butFlipsToggle() {
        // A single tap may flip a toggle directly, but NEVER fires an action (an action's first tap only ARMS).
        XCTAssertTrue(PillTapDispatch.activatesOnTap(kind: .toggle))
        XCTAssertFalse(PillTapDispatch.activatesOnTap(kind: .action))
    }

    // MARK: the arm-confirm transition law

    func test_disabledAction_isInert_neverArmsNeverFires() {
        // A disabled action (nothing to develop / delete) is inert — a tap is ignored whether or not it is armed.
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: false), .ignore)
        XCTAssertEqual(ActionGate.tap(isArmed: true, isEnabled: false), .ignore)
    }

    func test_firstTapArms_secondTapFires() {
        // First tap on an idle, enabled tile ARMS it; a second tap on the now-armed tile FIRES (confirms).
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: true), .arm)   // arm
        XCTAssertEqual(ActionGate.tap(isArmed: true, isEnabled: true), .fire)   // confirm
    }

    func test_tappingADifferentEnabledAction_arms_notFires() {
        // Tapping a DIFFERENT action (this tile is NOT the armed one) arms THIS one — the single-arm rule then
        // disarms whatever was armed (the pill's job), but the decision here is "arm", never "fire".
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: true), .arm)
    }

    func test_armWindow_isThreeSeconds() {
        // The arm window (and so the ring's race duration) is ~3s per the spec — pinned so a tweak is deliberate.
        XCTAssertEqual(ActionGate.armWindowSeconds, 3.0, accuracy: 0.0001)
    }

    // MARK: the confirm-cue assembly (the user-facing privacy copy ships WITH the feature)

    func test_developCue_namesCountAndDestination_thePrivacyLeakBoundary() {
        // Develop crosses the privacy-leak boundary (photos leave the on-device pocket for Apple Photos/iCloud),
        // so its confirm hint MUST state how many and WHERE. Assembled live from prefix + count + suffix.
        var kept = 3
        let develop = PillTool(id: "develop", glyph: "square.and.arrow.down", label: "Develop all",
                               kind: .action, isEnabled: { kept > 0 },
                               confirmCuePrefix: "Tap again to develop all ",
                               confirmCueSuffix: " to Photos",
                               confirmCueCount: { kept }, activate: {})
        XCTAssertEqual(develop.confirmCue, "Tap again to develop all 3 to Photos")
        kept = 12
        XCTAssertEqual(develop.confirmCue, "Tap again to develop all 12 to Photos")   // live, not cached
    }

    func test_productionDevelopTool_isGated_andNamesTheLeak() {
        // THE EXACT PRODUCTION DEVELOP TOOL (mirrors `LightTableView.lightTableTools`). Develop is the deliberate
        // publish-to-Photos and the irreversible leak boundary, so it MUST be a gated `.action`
        // (`requiresConfirm: true`, never a one-tap toggle), it must NEVER fire on a single tap, and its confirm
        // cue must name HOW MANY, WHERE they go, AND that it can't be undone.
        var kept = 3
        let develop = PillTool(id: "develop", glyph: "square.and.arrow.down", label: "Develop",
                               kind: .action, requiresConfirm: true, isEnabled: { kept > 0 },
                               confirmCuePrefix: "Tap again to develop all ",
                               confirmCueSuffix: " to Photos — this can't be taken back",
                               confirmCueCount: { kept }, activate: {})
        XCTAssertEqual(develop.kind, .action)
        XCTAssertTrue(develop.requiresConfirm)                          // two-tap gated, like Shred all
        XCTAssertFalse(PillTapDispatch.activatesOnTap(kind: develop.kind))   // never fires on one tap
        XCTAssertEqual(develop.confirmCue, "Tap again to develop all 3 to Photos — this can't be taken back")
        kept = 0
        XCTAssertNil(develop.confirmCue)                               // nothing hung -> inert, no cue, can't arm
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: develop.isEnabled()), .ignore)
    }

    func test_deleteCue_isAboutLosingShots_notLeaking_andNoDestinationTrailer() {
        // Delete all is on-device data-loss only (the kept drying line is sacred), so its copy is about losing
        // shots and carries NO "to Photos" trailer (no leak).
        let delete = PillTool(id: "shred", glyph: "trash", label: "Delete all", kind: .action,
                              isEnabled: { true },
                              confirmCuePrefix: "Tap again to delete all ",
                              confirmCueCount: { 7 }, activate: {})
        XCTAssertEqual(delete.confirmCue, "Tap again to delete all 7")
    }

    func test_disabledAction_showsNoConfirmCue() {
        // A disabled action (nothing to act on) resolves its cue to nil — the tile shows no "develop 0" hint
        // (and can't arm either, mirrored by `ActionGate.tap(... isEnabled: false) == .ignore`).
        var count = 0
        let develop = PillTool(id: "develop", glyph: "square.and.arrow.down", label: "Develop all",
                               kind: .action, isEnabled: { count > 0 },
                               confirmCuePrefix: "Tap again to develop all ",
                               confirmCueSuffix: " to Photos",
                               confirmCueCount: { count }, activate: {})
        XCTAssertNil(develop.confirmCue)
        count = 2
        XCTAssertEqual(develop.confirmCue, "Tap again to develop all 2 to Photos")
    }

    func test_toggleTool_hasNoConfirmCue() {
        let markers = PillTool(id: "markers", glyph: "viewfinder", label: "Markers", kind: .toggle,
                               isOn: { true }, activate: {})
        XCTAssertNil(markers.confirmCue)
    }

    func test_action_defaultsEnabled_whenNoIsEnabledProvided() {
        // Back-compat: an action without an explicit `isEnabled` defaults to enabled, so its cue assembles and
        // `ActionGate.tap` arms it.
        let delete = PillTool(id: "shred", glyph: "trash", label: "Delete all", kind: .action,
                              confirmCuePrefix: "Tap again to delete all ", confirmCueCount: { 5 }, activate: {})
        XCTAssertTrue(delete.isEnabled())
        XCTAssertEqual(delete.confirmCue, "Tap again to delete all 5")
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: delete.isEnabled()), .arm)
    }

    func test_countFreeCue_hasNoTrailingNumber_forNonCountedActions() {
        // X54 — an action whose stakes are NOT a number (person-removal's "Tap again to remove Alex") passes a
        // prefix with NO `confirmCueCount`; the cue must be exactly the prefix (+ optional suffix), never a stray
        // "0". The counted develop / shred paths are unaffected (covered above).
        let remove = PillTool(id: "loupe.removePerson", glyph: "person.slash.fill", label: "Remove", kind: .action,
                              isEnabled: { true },
                              confirmCuePrefix: "Tap again to remove Alex", activate: {})
        XCTAssertEqual(remove.confirmCue, "Tap again to remove Alex")

        // A count-free prefix WITH a suffix still assembles cleanly (prefix + suffix, no number between).
        let suffixed = PillTool(id: "x", glyph: "x", label: "X", kind: .action, isEnabled: { true },
                                confirmCuePrefix: "Tap again", confirmCueSuffix: " to finish", activate: {})
        XCTAssertEqual(suffixed.confirmCue, "Tap again to finish")

        // A disabled count-free action still shows no cue (mirrors the counted-action rule).
        let disabled = PillTool(id: "y", glyph: "y", label: "Y", kind: .action, isEnabled: { false },
                                confirmCuePrefix: "Tap again to remove Alex", activate: {})
        XCTAssertNil(disabled.confirmCue)
    }
}
