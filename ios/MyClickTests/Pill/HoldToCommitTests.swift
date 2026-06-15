import XCTest
@testable import MyClick

/// The hold-to-commit law + the tap-dispatch destructive guard. Pure logic extracted from the pill view.
final class HoldToCommitTests: XCTestCase {
    func test_committed_onlyAtFullRing() {
        XCTAssertFalse(HoldCommit.committed(progress: 0))
        XCTAssertFalse(HoldCommit.committed(progress: 0.5))
        XCTAssertFalse(HoldCommit.committed(progress: 0.99))   // release-early CANCELS
        XCTAssertTrue(HoldCommit.committed(progress: 1.0))     // full ring commits
        XCTAssertTrue(HoldCommit.committed(progress: 1.2))     // overshoot still commits
    }

    func test_tapNeverActivatesDestructiveFinalizer() {
        // A single tap may flip a toggle, but NEVER fires a hold-to-commit finalizer.
        XCTAssertTrue(PillTapDispatch.activatesOnTap(kind: .toggle))
        XCTAssertFalse(PillTapDispatch.activatesOnTap(kind: .holdToCommit))
    }

    func test_holdTool_holdCueAssemblesLiveCount() {
        var n = 7
        let shred = PillTool(id: "shred", glyph: "trash", swipeGlyph: "arrow.up", kind: .holdToCommit,
                             holdCuePrefix: "shred ", holdCueCount: { n }, activate: {})
        XCTAssertEqual(shred.holdCue, "shred 7?")
        n = 3
        XCTAssertEqual(shred.holdCue, "shred 3?")   // live, not cached
    }

    func test_toggleTool_hasNoHoldCue() {
        let markers = PillTool(id: "markers", glyph: "viewfinder", kind: .toggle, isOn: { true }, activate: {})
        XCTAssertNil(markers.holdCue)
        XCTAssertNil(markers.swipeGlyph)   // toggles carry NO swipe glyph
    }

    func test_disabledFinalizer_showsNoHoldCue_inert() {
        // Fix 4a: a finalizer with nothing to act on (no kept frames / no undecided negatives) is INERT — its
        // hold cue resolves to nil, so the pill never shows "develop 0?" / "shred 0?". (The view's `startHold`
        // also guards on the same `isEnabled`, so no ring fills and no commit is reachable.)
        var count = 0
        let develop = PillTool(id: "develop", glyph: "square.and.arrow.down", swipeGlyph: "arrow.down",
                               kind: .holdToCommit, isEnabled: { count > 0 },
                               holdCuePrefix: "develop ", holdCueCount: { count }, activate: {})
        XCTAssertNil(develop.holdCue)        // disabled (count 0) -> NO cue, never "develop 0?"
        count = 3
        XCTAssertEqual(develop.holdCue, "develop 3?")   // enabled again -> live cue returns
    }

    func test_finalizer_defaultsEnabled_whenNoIsEnabledProvided() {
        // Back-compat: a finalizer constructed without an explicit `isEnabled` defaults to enabled, so the cue
        // assembles as before (no behaviour change for tools that don't opt into the inert gate).
        let shred = PillTool(id: "shred", glyph: "trash", swipeGlyph: "arrow.up", kind: .holdToCommit,
                             holdCuePrefix: "shred ", holdCueCount: { 5 }, activate: {})
        XCTAssertTrue(shred.isEnabled())
        XCTAssertEqual(shred.holdCue, "shred 5?")
    }
}
