import XCTest
import RecognitionKit
@testable import MyClick

final class AttentionGateTests: XCTestCase {

    func test_needsAttention_falseWhileRendering() {
        XCTAssertFalse(AttentionGate.needsAttention(
            state: .rendering, reasons: [.awaitingReview], acknowledgedAt: nil))
    }

    func test_needsAttention_trueUntilAcknowledged() {
        XCTAssertTrue(AttentionGate.needsAttention(
            state: .undecided, reasons: [.awaitingReview], acknowledgedAt: nil))
        XCTAssertFalse(AttentionGate.needsAttention(
            state: .undecided, reasons: [.awaitingReview], acknowledgedAt: Date()))
    }

    func test_needsAttention_legacyNilReasons_needsAck() {
        // Pre-#668 sidecars: nil reasons still require acknowledgement before develop.
        XCTAssertTrue(AttentionGate.needsAttention(
            state: .undecided, reasons: nil, acknowledgedAt: nil))
        XCTAssertFalse(AttentionGate.needsAttention(
            state: .undecided, reasons: nil, acknowledgedAt: Date()))
    }

    func test_canDevelop_blockedWithoutAck() {
        let stamp = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let result = AttentionGate.canDevelop(
            state: .stamped, reasons: [.awaitingReview], acknowledgedAt: nil,
            cachedRosterStamp: stamp, liveRosterStamp: stamp, rosterKnown: true)
        XCTAssertEqual(result, .blocked(.attentionRequired))
    }

    func test_canDevelop_blockedWhenRosterUncertain() {
        let stamp = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let result = AttentionGate.canDevelop(
            state: .stamped, reasons: [.awaitingReview], acknowledgedAt: Date(),
            cachedRosterStamp: stamp, liveRosterStamp: stamp, rosterKnown: false)
        XCTAssertEqual(result, .blocked(.rosterUncertain))
    }

    func test_canDevelop_blockedWhenRosterChanged() {
        let person = EnrolledPerson(name: "A", captures: [])
        let old = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let live = RosterVersionStamp.make(roster: [person], clickRefs: nil)
        let result = AttentionGate.canDevelop(
            state: .stamped, reasons: [.awaitingReview], acknowledgedAt: Date(),
            cachedRosterStamp: old, liveRosterStamp: live, rosterKnown: true)
        XCTAssertEqual(result, .blocked(.rosterChanged))
    }

    func test_canDevelop_allowedWhenAckedAndStampMatches() {
        let stamp = RosterVersionStamp.make(roster: [], clickRefs: [UUID()])
        let result = AttentionGate.canDevelop(
            state: .stamped, reasons: [.awaitingReview], acknowledgedAt: Date(),
            cachedRosterStamp: stamp, liveRosterStamp: stamp, rosterKnown: true)
        XCTAssertEqual(result, .allowed)
    }

    func test_consentEvaluation_raisesConsentChangedAndClearsAck() {
        let old = RosterVersionStamp.make(roster: [], clickRefs: nil)
        let live = RosterVersionStamp.make(
            roster: [EnrolledPerson(name: "B", captures: [])], clickRefs: nil)
        let result = AttentionGate.reasonsAfterConsentEvaluation(
            previous: [.awaitingReview],
            cachedRosterStamp: old,
            liveRosterStamp: live,
            rosterKnown: true,
            hasUnresolvedTracks: false,
            wasAcknowledged: true)
        XCTAssertTrue(result.reasons.contains(.consentChanged))
        XCTAssertTrue(result.clearAcknowledgement)
        XCTAssertTrue(result.reasons.contains(.awaitingReview))
    }

    func test_rosterVersionStamp_stableAcrossOrder() {
        let a = EnrolledPerson(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                               name: "A", captures: [])
        let b = EnrolledPerson(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                               name: "B", captures: [])
        let s1 = RosterVersionStamp.make(roster: [a, b], clickRefs: nil)
        let s2 = RosterVersionStamp.make(roster: [b, a], clickRefs: nil)
        XCTAssertEqual(s1, s2)
    }
}
