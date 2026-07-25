import XCTest
import RecognitionKit
@testable import MyClick

/// Tests for the arm-then-confirm gate on REMOVING A PERSON — the app's most irreversible action.
///
/// The defect these lock down: both destructive roster paths (the My Family swipe and the person
/// screen's "Remove from roster") purged immediately, with no warning and no arm-then-confirm, and the
/// person-screen path additionally swallowed the failure with a `try?` and dismissed as though the
/// removal had worked.
///
/// So the two load-bearing invariants here are:
///   1. the destructive call does NOT fire until the removal is CONFIRMED — arming performs nothing;
///   2. a purge failure SURFACES rather than being reported (or dismissed) as success.
@MainActor
final class RosterRemovalTests: XCTestCase {

    // MARK: - Fixtures

    private func person(_ name: String) -> EnrolledPerson {
        EnrolledPerson(id: UUID(), name: name, captures: [])
    }

    /// A stand-in for `RosterAuthority.delete`: records every id it is asked to purge, and can be told
    /// to throw for a chosen id so the fail-loud path is exercised.
    private final class DeleteSpy {
        private(set) var purged: [UUID] = []
        var throwsFor: Set<UUID> = []
        struct Boom: Error {}

        func delete(_ id: UUID) async throws {
            purged.append(id)
            if throwsFor.contains(id) { throw Boom() }
        }
    }

    // MARK: - The copy (founder-approved, verbatim on BOTH paths)

    func test_confirmMessage_isTheFounderApprovedCopy() {
        // Verbatim. Both the swipe banner and the person screen's armed button show THIS string, so a
        // drift on either surface is a drift on both — and the honest forward-only limit is the point
        // of the sentence, not decoration.
        XCTAssertEqual(
            RosterRemoval.confirmMessage,
            "Their face data is deleted and they stop being recognised everywhere. It's forward-only — it doesn't reach photos already taken.")
    }

    func test_failureMessage_isOneVoiceAcrossBothPaths() {
        // A failed swipe and a failed button must read identically; this is the single source.
        XCTAssertEqual(RosterRemoval.failureMessage, "We couldn't remove them. Please try again.")
    }

    // MARK: - Arming (the swipe) performs NOTHING

    func test_requestRemoval_armsTheSwipedPerson_withoutPurging() {
        // THE DEFECT: this used to purge on the spot. `requestRemoval` has no delete seam at all — it
        // can only snapshot — so a swipe cannot reach the server however the view wires it.
        let ada = person("Ada")
        let pending = RosterRemoval.requestRemoval(ada, serverSourcedIDs: [])
        XCTAssertEqual(pending?.id, ada.id, "the swipe arms exactly the swiped row")
        XCTAssertEqual(pending?.name, "Ada", "the name is snapshotted so the banner can name who is going")
    }

    func test_swipeThenConfirm_purgesOnlyOnTheConfirm() async {
        // The two-step in full: ARM does not fire the destructive call; CONFIRM does. This is the whole
        // fix expressed as one test.
        let spy = DeleteSpy()
        let ada = person("Ada")

        let pending = RosterRemoval.requestRemoval(ada, serverSourcedIDs: [])
        XCTAssertNotNil(pending, "the swipe armed")
        XCTAssertTrue(spy.purged.isEmpty, "ARMING MUST NOT PURGE — nothing has been confirmed yet")

        let failure = await RosterRemoval.purge(pending!.id) { try await spy.delete($0) }
        XCTAssertNil(failure)
        XCTAssertEqual(spy.purged, [ada.id], "the confirm — and only the confirm — fires the purge")
    }

    // MARK: - Arming: which rows are eligible

    func test_requestRemoval_serverSourcedRow_armsNothing() {
        // #473: a server-sourced row has no LOCAL record to swipe-delete, so the swipe is a no-op rather
        // than arming a purge that has nothing on this device to purge.
        let cloud = person("Ben")
        XCTAssertNil(RosterRemoval.requestRemoval(cloud, serverSourcedIDs: [cloud.id]))
    }

    func test_requestRemoval_localRowAmongServerSourcedOnes_stillArms() {
        // Only the swiped person's own id is consulted — an unrelated server-sourced row never blocks it.
        let local = person("Ada")
        let cloud = person("Ben")
        let pending = RosterRemoval.requestRemoval(local, serverSourcedIDs: [cloud.id])
        XCTAssertEqual(pending?.id, local.id)
        XCTAssertEqual(pending?.name, "Ada")
    }

    // MARK: - The confirm title names who is going

    func test_confirmTitle_namesThePerson() {
        let pending = RosterRemoval.Pending(id: UUID(), name: "Ada")
        XCTAssertEqual(RosterRemoval.confirmTitle(for: pending), "Remove Ada",
                       "the deliberate second tap must never be a blind one")
    }

    // MARK: - The confirmed purge

    func test_purge_deletesTheConfirmedPerson() async {
        let spy = DeleteSpy()
        let id = UUID()
        let failure = await RosterRemoval.purge(id) { try await spy.delete($0) }
        XCTAssertNil(failure, "nil is the success contract the callers gate `dismiss()` on")
        XCTAssertEqual(spy.purged, [id])
    }

    // MARK: - FAIL LOUD: a purge failure surfaces, it is never reported as success

    func test_purge_failureSurfaces_ratherThanReportingSuccess() async {
        // THE `try?` DEFECT: the person screen swallowed this throw and dismissed as though the removal
        // had worked. `purge` hands back the user-facing line, which the callers are obliged to state.
        let spy = DeleteSpy()
        let id = UUID()
        spy.throwsFor = [id]
        let failure = await RosterRemoval.purge(id) { try await spy.delete($0) }
        XCTAssertEqual(failure, RosterRemoval.failureMessage,
                       "a failed purge must NOT come back as success — the caller has to surface this")
    }

    func test_purge_failure_isNeverSilent() async {
        // Belt-and-braces on the same invariant, stated as the thing that regressed: there is no input
        // for which a throwing delete returns nil (which is what `try?` effectively did).
        let spy = DeleteSpy()
        let id = UUID()
        spy.throwsFor = [id]
        // Hoisted out of the assertion: XCTAssert* take autoclosures, which cannot carry an `await`.
        let failure = await RosterRemoval.purge(id) { try await spy.delete($0) }
        XCTAssertNotNil(failure)
    }

}
