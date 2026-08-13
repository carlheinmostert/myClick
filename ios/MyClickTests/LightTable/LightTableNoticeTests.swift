import XCTest
@testable import MyClick

/// A REFUSAL MUST NEVER LOOK LIKE A SILENT NO-OP, AND THE MESSAGE MUST HAVE AN OWNER.
///
/// Before C49 the Light Table's refusal string (`LightTableSession.lastError`) had no owner and no clock of
/// its own. The DWELL lived in a SwiftUI `.task` inside `LightTableView.errorBanner`, and that had three
/// defects, all of which this file pins down on the model side:
///
///  1. No `isCancelled` guard. `try?` swallowed the `CancellationError` and the very next line ran, so
///     UNMOUNTING the banner DESTROYED the message. That is why part (b) of C49 — not mounting the table's
///     banner while the loupe presents — could not ship without part (c).
///  2. No `id:`. An identical string raised twice kept view identity and inherited the FIRST countdown, so
///     the second refusal could vanish almost immediately.
///  3. An unconditional clear. The body nilled `session.lastError` regardless of WHICH string it had been
///     handed, so the Publish status capsule — the same chrome, a different message — wiped a live refusal.
///
/// The lifetime now lives on the session: one cancel-and-replace `Task` behind a monotonic generation token,
/// with the dwell chosen ONCE at raise time from the surface that was presenting (4s on the table, 6s in the
/// loupe — Carl's numbers). A later surface change re-points the OWNER and never re-arms the clock.
///
/// WHAT THIS FILE DOES NOT CATCH — stated plainly, because everything visual here is device-only:
///
///  1. It does NOT prove any VIEW mounts the banner. The Light Table is not simulator-renderable and
///     `MyClickTests` is a `bundle.unit-test` target with no XCUITest sibling, so a future render site that
///     reads `session.lastError` WITHOUT gating on `noticeSurface` would pass every test in this file.
///  2. It does NOT prove the Publish flash no longer wipes a refusal. That fix is the ABSENCE of a `.task`
///     in a SwiftUI view plus an injected `onDismiss`, and no unit test can observe either.
///  3. It never races the real timer. Cancellation is asserted STRUCTURALLY via `noticeAutoClearIsArmed`
///     rather than by sleeping out a 4s/6s wall clock, so "the message really did disappear after six
///     seconds on a real device" is not covered here.
///  4. It says nothing about whether 4s and 6s FEEL right. Those are founder numbers, judged on device, in
///     portrait, in hand.
///  5. It does not model the ~0.2s loupe close window, in which a refusal raised while the loupe is fading
///     draws on the table over it. Carl accepted that; no state was added for it.
@MainActor
final class LightTableNoticeTests: XCTestCase {

    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("notice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func store() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: key)
    }

    // MARK: - 1. the numbers, pinned where no view can invent its own

    /// The loupe holds a message longer than the table because the user is concentrating on one photo there.
    /// Pinned as a test because these are founder numbers, not an implementation detail a refactor may drift.
    func test_theLoupeDwellsLongerThanTheTable() {
        XCTAssertEqual(LightTableNoticeDwell.table, .seconds(4))
        XCTAssertEqual(LightTableNoticeDwell.loupe, .seconds(6))
        XCTAssertEqual(LightTableNoticeDwell.dwell(for: .table), .seconds(4))
        XCTAssertEqual(LightTableNoticeDwell.dwell(for: .loupe), .seconds(6))
        XCTAssertGreaterThan(LightTableNoticeDwell.loupe, LightTableNoticeDwell.table,
                             "the loupe must hold a refusal longer than the strip does")
    }

    // MARK: - 2. raising owns the message AND arms exactly one clock

    /// The whole point of the façade: no refusal site can raise a message WITHOUT arming a dwell, and the
    /// notice records who owns it. A fresh session presents the table.
    func test_raisingArmsExactlyOneAutoClearOnTheCurrentSurface() throws {
        let session = LightTableSession(store: try store())
        XCTAssertNil(session.notice)
        XCTAssertFalse(session.noticeAutoClearIsArmed)
        XCTAssertEqual(session.noticeSurface, .table, "a fresh session presents the film strip")

        session.raiseNotice("Depth of field isn't available for this photo.")

        XCTAssertEqual(session.lastError, "Depth of field isn't available for this photo.")
        XCTAssertEqual(session.notice?.surface, .table)
        XCTAssertTrue(session.noticeAutoClearIsArmed, "a raised refusal must always carry a clock")
    }

    /// Raised while the loupe presents, the notice is stamped `.loupe` — which is both what makes the loupe's
    /// banner draw it and what selects the 6s dwell.
    func test_raisingInTheLoupeTakesTheLoupeDwell() throws {
        let session = LightTableSession(store: try store())
        session.setNoticeSurface(.loupe)
        session.raiseNotice("You can't blur a Live Photo by hand.")

        XCTAssertEqual(session.notice?.surface, .loupe)
        XCTAssertEqual(LightTableNoticeDwell.dwell(for: try XCTUnwrap(session.notice).surface), .seconds(6))
        XCTAssertTrue(session.noticeAutoClearIsArmed)
    }

    // MARK: - 3. dismissal cancels the timer, not just the string

    /// The old tap-to-dismiss only nilled the string and left a live task behind, which would later clear a
    /// message it was never armed for. Cancelling is the fix, and it is asserted structurally.
    func test_dismissCancelsTheTimerNotJustTheString() throws {
        let session = LightTableSession(store: try store())
        session.raiseNotice("Couldn't save that edit. Nothing was changed.")
        XCTAssertTrue(session.noticeAutoClearIsArmed)

        session.dismissNotice()

        XCTAssertNil(session.notice)
        XCTAssertNil(session.lastError)
        XCTAssertFalse(session.noticeAutoClearIsArmed,
                       "dismissing must retire the clock too, or it will later clear someone else's message")
    }

    // MARK: - 4. the identical-string trap

    /// Defect (2): the same sentence raised twice used to keep view identity and inherit the first countdown,
    /// so the second refusal could blink out almost at once. The generation token is what makes the second
    /// raise a genuinely new notice — observable here as a strictly later `raisedAt`.
    func test_repeatingTheSameStringRestartsTheDwell() async throws {
        let session = LightTableSession(store: try store())
        session.raiseNotice("X")
        let first = try XCTUnwrap(session.notice).raisedAt

        try await Task.sleep(for: .milliseconds(5))
        session.raiseNotice("X")
        let second = try XCTUnwrap(session.notice).raisedAt

        XCTAssertGreaterThan(second, first,
                             "an identical string raised again must get its own full turn, not the remains of the first")
        XCTAssertTrue(session.noticeAutoClearIsArmed)
    }

    // MARK: - 5. the surface hand-off re-points the owner, never the clock

    /// Opening or closing the loupe changes which banner DRAWS a live message; it must not restart or shorten
    /// its life. Re-arming was tried and rejected: it deleted a 6s loupe refusal on the spot when the loupe
    /// closed past 4s, and flashed a table refusal for 0.1s when the loupe opened at 3.9s.
    func test_theSurfaceHandOffRePointsTheOwnerWithoutTouchingTheClock() throws {
        let session = LightTableSession(store: try store())
        session.raiseNotice("Couldn't develop that photo.")
        let raised = try XCTUnwrap(session.notice)

        session.setNoticeSurface(.loupe)

        XCTAssertEqual(session.noticeSurface, .loupe, "the loupe now presents")
        XCTAssertEqual(session.notice?.surface, .table, "the LIVE notice keeps the surface it was raised with")
        XCTAssertEqual(session.notice?.raisedAt, raised.raisedAt, "the hand-off must not re-stamp the clock")
        XCTAssertEqual(session.notice?.text, raised.text)
    }

    // MARK: - 6. an empty message is not a banner

    /// A blank or whitespace-only refusal would render an empty frosted capsule that says nothing at all —
    /// the visual form of a silent no-op. It dismisses instead.
    func test_anEmptyStringDismissesRatherThanRaisingABlankBanner() throws {
        let session = LightTableSession(store: try store())
        session.raiseNotice("something real")
        XCTAssertNotNil(session.notice)

        session.raiseNotice("   \n ")

        XCTAssertNil(session.notice, "whitespace is not a message")
        XCTAssertNil(session.lastError)
        XCTAssertFalse(session.noticeAutoClearIsArmed)
    }

    // MARK: - 7. powering the table down drops the notice AND the surface

    /// A refusal is transient by definition, and powering the table down removes BOTH render sites. Re-opening
    /// must never start holding a stale refusal, or pointing at a loupe that is no longer up.
    func test_poweringTheTableDownDropsTheNoticeAndTheSurface() throws {
        let session = LightTableSession(store: try store())
        session.setSurfaceActive(true)
        session.setNoticeSurface(.loupe)
        session.raiseNotice("Couldn't erase that person. Nothing was changed.")
        XCTAssertNotNil(session.notice)

        session.setSurfaceActive(false)

        XCTAssertNil(session.notice)
        XCTAssertFalse(session.noticeAutoClearIsArmed, "no clear-task may dangle past power-down")
        XCTAssertEqual(session.noticeSurface, .table, "ownership goes back to the strip")
    }

    // MARK: - 8. the façade still behaves like the plain string it replaced

    /// ~67 raise sites and `ManualBlurMediaGateTests` assign and read `session.lastError` as an ordinary
    /// optional string. The façade must keep reading exactly that way, or C49 becomes a 67-site rewrite.
    func test_theFacadeStillReadsAndWritesLikeAPlainString() throws {
        let session = LightTableSession(store: try store())
        XCTAssertNil(session.lastError)

        session.lastError = "You can't blur a video by hand."
        XCTAssertEqual(session.lastError, "You can't blur a video by hand.")
        XCTAssertNotNil(session.notice, "writing through the façade must still mint a notice with an owner")
        XCTAssertTrue(session.noticeAutoClearIsArmed, "and must still arm a dwell — that is the point of the façade")

        session.lastError = nil
        XCTAssertNil(session.lastError)
        XCTAssertNil(session.notice)
        XCTAssertFalse(session.noticeAutoClearIsArmed)
    }
}
