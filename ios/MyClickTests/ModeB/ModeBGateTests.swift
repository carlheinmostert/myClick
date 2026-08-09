import XCTest
import RecognitionKit
@testable import MyClick

final class ModeBGateTests: XCTestCase {
    private func person() -> EnrolledPerson {
        EnrolledPerson(id: UUID(), name: "Sam", captures: [])
    }

    func test_ready_proceedsWithRoster() {
        let snap = BackendRosterProvider.RosterSnapshot(roster: [person()], outcome: .ready(contributing: []))
        guard case let .proceed(roster, banner, _) = ModeBGate.decide(snap) else { return XCTFail("expected proceed") }
        XCTAssertEqual(roster.count, 1)
        XCTAssertNil(banner)
    }

    func test_outOfPremises_isBlockedWithReason() {
        let snap = BackendRosterProvider.RosterSnapshot.empty(.outOfPremises)
        guard case let .blocked(reason) = ModeBGate.decide(snap) else { return XCTFail("expected blocked") }
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("premises"))
    }

    func test_preciseLocationOff_isBlockedNamingTheFix() {
        let snap = BackendRosterProvider.RosterSnapshot.empty(.preciseLocationOff)
        guard case let .blocked(reason) = ModeBGate.decide(snap) else { return XCTFail("expected blocked") }
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("Precise Location"), "names the real cause")
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("Settings"), "points to the fix")
    }

    func test_noCaptureClick_isBlocked() {
        guard case .blocked = ModeBGate.decide(.empty(.noCaptureClick)) else { return XCTFail("expected blocked") }
    }

    /// A77 — the block names the ROLE in the product's own word. `noCaptureClick` is the internal
    /// `can_capture` predicate; the user copy for it is PHOTOGRAPHER, never capture/capturer.
    func test_noCaptureClick_reasonSaysPhotographerNotCapture() {
        guard case let .blocked(reason) = ModeBGate.decide(.empty(.noCaptureClick)) else {
            return XCTFail("expected blocked")
        }
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("photographer"), reason)
        XCTAssertFalse(reason.lowercased().contains("captur"),
                       "user copy must never carry the internal word: \(reason)")
    }

    func test_signedOut_isBlocked() {
        guard case .blocked = ModeBGate.decide(.empty(.signedOut)) else { return XCTFail("expected blocked") }
    }

    func test_emptyRoster_proceedsObscuringEveryone() {
        guard case let .proceed(roster, banner, _) = ModeBGate.decide(.empty(.emptyRoster)) else { return XCTFail() }
        XCTAssertTrue(roster.isEmpty)              // everyone obscured (fail-closed floor B)
        XCTAssertNotNil(banner)                    // but the UI explains why
    }

    func test_faults_proceedObscuringEveryone_withBanner() {
        for outcome: BackendRosterProvider.RosterOutcome in [.decryptFailed, .premisesUnavailable] {
            guard case let .proceed(roster, banner, _) = ModeBGate.decide(.empty(outcome)) else {
                return XCTFail("expected proceed for \(outcome)")
            }
            XCTAssertTrue(roster.isEmpty)
            XCTAssertNotNil(banner)
        }
    }

    func test_ready_carriesTheContributingClickIDs() {
        let a = BackendRosterProvider.ClickRef(clickID: UUID(), name: "3B")
        let b = BackendRosterProvider.ClickRef(clickID: UUID(), name: "Marketing")
        let snap = BackendRosterProvider.RosterSnapshot(
            roster: [person()],
            outcome: .ready(contributing: [a, b]))
        guard case .proceed(_, _, let clickIDs) = ModeBGate.decide(snap) else {
            return XCTFail("expected proceed")
        }
        XCTAssertEqual(Set(clickIDs), Set([a.clickID, b.clickID]))
    }

    func test_emptyRoster_proceedsWithNoClickIDs() {
        let snap = BackendRosterProvider.RosterSnapshot(roster: [], outcome: .emptyRoster)
        guard case .proceed(_, _, let clickIDs) = ModeBGate.decide(snap) else {
            return XCTFail("expected proceed")
        }
        XCTAssertTrue(clickIDs.isEmpty)
    }
}
