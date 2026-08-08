import XCTest
@testable import MyClick

/// `ClickRenameModel` — the Click-rename commit rules.
///
/// These exist because the rename shipped broken and nothing caught it. The commit lived in a
/// `private func` on `ClickDetailView`, so the one path that worked (the keyboard's return key) and
/// the many that silently did nothing were equally untestable. Every rule the fix depends on is
/// asserted here: what counts as a no-op, that a duplicate trigger does not send a second write, that
/// a failure reverts the field, and — the point of the whole exercise — that a failure raised while
/// the screen is being torn down reaches a surviving ancestor instead of a dead alert.
@MainActor
final class ClickRenameModelTests: XCTestCase {

    private let clickID = UUID()

    /// A model wired to counting fakes. `sealFails` / `writeFails` drive the two failure paths
    /// independently, because a seal failure (not a member, no held key) and a transport failure are
    /// different causes that must produce the same honest outcome.
    private func makeModel(
        name: String,
        sealFails: Bool = false,
        writeFails: Bool = false,
        writes: Writes = Writes(),
        onCommitted: @escaping (String) -> Void = { _ in }
    ) -> ClickRenameModel {
        ClickRenameModel(
            clickID: clickID,
            name: name,
            seal: { plaintext, _ in
                if sealFails { throw TestError.boom }
                return Data(plaintext.utf8)
            },
            write: { _, ciphertext in
                if writeFails { throw TestError.boom }
                writes.record(ciphertext)
            },
            onCommitted: onCommitted)
    }

    private enum TestError: Error { case boom }

    /// Records what actually reached the network, so "did it write twice?" is an assertion rather than
    /// an inference.
    final class Writes: @unchecked Sendable {
        private(set) var sent: [String] = []
        func record(_ ciphertext: String) { sent.append(ciphertext) }
        var count: Int { sent.count }
    }

    /// The plaintext a fake write received, recovered through the same base64 the real path uses.
    private func plaintext(of ciphertext: String) -> String? {
        Data(base64Encoded: ciphertext).flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: - The happy path

    func test_commit_persistsTheNewName_andAdvancesTheCommittedValue() async {
        let writes = Writes()
        let model = makeModel(name: "Old", writes: writes)
        model.editedName = "New"

        await model.commit()

        XCTAssertEqual(writes.count, 1, "one edit is one write")
        XCTAssertEqual(plaintext(of: writes.sent[0]), "New", "the NEW name is what gets sealed and sent")
        XCTAssertEqual(model.committedName, "New", "the committed value advances only after the write lands")
        XCTAssertEqual(model.editedName, "New")
        XCTAssertNil(model.failure)
    }

    func test_commit_trimsSurroundingWhitespaceBeforeSending() async {
        let writes = Writes()
        let model = makeModel(name: "Old", writes: writes)
        model.editedName = "  Greenfield 3B  "

        await model.commit()

        XCTAssertEqual(plaintext(of: writes.sent[0]), "Greenfield 3B")
        XCTAssertEqual(model.editedName, "Greenfield 3B", "the field settles on the trimmed value, not the typed one")
    }

    func test_commit_notifiesTheCaller_soTheListAndNameCacheRefresh() async {
        var notified: [String] = []
        let model = makeModel(name: "Old", onCommitted: { notified.append($0) })
        model.editedName = "New"

        await model.commit()

        XCTAssertEqual(notified, ["New"], "the caller's onChange runs exactly once, with the new name")
    }

    // MARK: - The no-ops (every exit route calls commit, so these must be cheap and silent)

    func test_commit_withNoChange_writesNothingAndSaysNothing() async {
        let writes = Writes()
        let model = makeModel(name: "Same", writes: writes)
        model.editedName = "Same"

        await model.commit()

        XCTAssertEqual(writes.count, 0, "an unchanged name must never reach the network")
        XCTAssertNil(model.failure, "nothing happened, so nothing is wrong")
    }

    func test_commit_withABlankName_revertsAndWritesNothing() async {
        let writes = Writes()
        let model = makeModel(name: "Greenfield 3B", writes: writes)
        model.editedName = "   "

        await model.commit()

        XCTAssertEqual(writes.count, 0, "a Click is never renamed to nothing")
        XCTAssertEqual(model.editedName, "Greenfield 3B", "the field snaps back to the last good name")
        XCTAssertEqual(model.committedName, "Greenfield 3B")
        XCTAssertNil(model.failure, "a blank edit is a no-op, not a failure — it must not raise an alert")
    }

    func test_hasPendingEdit_isFalseForUnchangedAndBlank_soExitPathsSkipTheWork() {
        let model = makeModel(name: "Greenfield 3B")

        XCTAssertFalse(model.hasPendingEdit, "untouched")
        model.editedName = "   "
        XCTAssertFalse(model.hasPendingEdit, "blank is not a pending rename")
        model.editedName = "  Greenfield 3B "
        XCTAssertFalse(model.hasPendingEdit, "same name with stray spaces is not a pending rename")
        model.editedName = "Greenfield 3C"
        XCTAssertTrue(model.hasPendingEdit)
    }

    // MARK: - The duplicate-write guard

    /// THE RACE THE FIX INTRODUCES IF UNGUARDED. `committedName` only advances after the round-trip, so
    /// two triggers firing close together — tapping away, then immediately tapping Done — both see the
    /// edit as "changed" and both send it. One rename must be one write.
    func test_twoTriggersForTheSameName_sendOneWrite() async {
        let writes = Writes()
        let model = makeModel(name: "Old", writes: writes)
        model.editedName = "New"

        async let first: Void = model.commit()
        async let second: Void = model.commit()
        _ = await (first, second)

        XCTAssertEqual(writes.count, 1, "the second trigger is a duplicate of the first, not a new intent")
        XCTAssertEqual(model.committedName, "New")
    }

    /// The guard must not block a genuine second rename — only a repeat of the one in flight.
    func test_aDifferentNameAfterACommit_stillWrites() async {
        let writes = Writes()
        let model = makeModel(name: "Old", writes: writes)

        model.editedName = "First"
        await model.commit()
        model.editedName = "Second"
        await model.commit()

        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(plaintext(of: writes.sent[1]), "Second")
        XCTAssertEqual(model.committedName, "Second")
    }

    // MARK: - Failure, and where it is told

    func test_aFailedWrite_revertsTheFieldAndRaisesTheInViewAlert() async {
        let model = makeModel(name: "Greenfield 3B", writeFails: true)
        model.editedName = "ZZTEST"

        await model.commit(surfacing: .inView)

        XCTAssertEqual(model.editedName, "Greenfield 3B", "a failed rename does not leave a lie in the field")
        XCTAssertEqual(model.committedName, "Greenfield 3B", "nothing was persisted, so nothing advanced")
        XCTAssertNotNil(model.failure, "fail loud — never a silent fallback")
    }

    /// A seal failure is a DIFFERENT cause (not a member, no held group key) and must never fall back to
    /// sending a plaintext Click name. It fails exactly like a transport failure.
    func test_aFailedSeal_writesNothingAndStillFailsLoud() async {
        let writes = Writes()
        let model = makeModel(name: "Greenfield 3B", sealFails: true, writes: writes)
        model.editedName = "ZZTEST"

        await model.commit(surfacing: .inView)

        XCTAssertEqual(writes.count, 0, "a name that cannot be sealed is never sent")
        XCTAssertNotNil(model.failure)
        XCTAssertEqual(model.editedName, "Greenfield 3B")
    }

    /// THE POINT OF THE `Surface` SPLIT. On an exit path the screen is gone, so its own alert can never
    /// present — the message must go to the surviving ancestor, and must NOT also arm the dead alert.
    func test_aFailureOnTheWayOut_goesToTheAncestorAndNotTheDeadAlert() async {
        var escalated: [String] = []
        let model = makeModel(name: "Greenfield 3B", writeFails: true)
        model.editedName = "ZZTEST"

        await model.commit(surfacing: .onAncestor { escalated.append($0) })

        XCTAssertEqual(escalated.count, 1, "the message reaches a screen that still exists")
        XCTAssertNil(model.failure,
                     "the torn-down screen's alert stays disarmed — otherwise it fires on a later re-entry")
        XCTAssertEqual(model.editedName, "Greenfield 3B")
    }

    func test_aSuccessOnTheWayOut_escalatesNothing() async {
        var escalated: [String] = []
        let model = makeModel(name: "Old")
        model.editedName = "New"

        await model.commit(surfacing: .onAncestor { escalated.append($0) })

        XCTAssertTrue(escalated.isEmpty, "a rename that worked has nothing to report")
        XCTAssertEqual(model.committedName, "New")
    }

    /// A failure followed by a successful retry must clear the alert — a stale message on a screen that
    /// now shows the right name is its own small lie.
    func test_aSuccessAfterAFailure_clearsTheAlert() async {
        let model = makeModel(name: "Old", writeFails: true)
        model.editedName = "New"
        await model.commit(surfacing: .inView)
        XCTAssertNotNil(model.failure)

        let healthy = makeModel(name: "Old")
        healthy.failure = "stale"
        healthy.editedName = "New"
        await healthy.commit(surfacing: .inView)

        XCTAssertNil(healthy.failure)
        XCTAssertEqual(healthy.committedName, "New")
    }
}
