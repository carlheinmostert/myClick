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
}
