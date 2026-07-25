import XCTest
@testable import MyClick

/// Pins `AuthSessionModel.raiseGate()` — the sign-out path that re-arms the root login gate.
///
/// Before it existed the gate was strictly one-way: `dismissGate()` was the only writer of
/// `.dismissed` and nothing wrote back, so signing out left the user standing inside the Settings
/// navigation stack on a half-drawn account screen. These tests pin the three things raising the gate
/// has to do beyond flipping a state, each of which is a way the gate would otherwise come back down
/// or come up carrying the previous account's data.
@MainActor
final class AuthSessionGateTests: XCTestCase {

    override func setUp() {
        super.setUp()
        PendingInviteStore.clear()
    }

    override func tearDown() {
        PendingInviteStore.clear()
        super.tearDown()
    }

    func test_raiseGate_putsTheGateBackUp() {
        let session = AuthSessionModel()

        session.raiseGate()

        XCTAssertEqual(session.gate, .signedOut)
        XCTAssertTrue(session.isGateUp)
    }

    /// Idempotent — raising an already-raised gate re-lands the same state rather than cycling it.
    func test_raiseGate_isIdempotent() {
        let session = AuthSessionModel()

        session.raiseGate()
        session.raiseGate()

        XCTAssertEqual(session.gate, .signedOut)
    }

    /// OFFLINE MODE MUST BE DISENGAGED. Offline mode means "a saved session is held but the server is
    /// unreachable, so run on cached Click data" — sign-out destroys the session half of that premise.
    /// Worse, `refreshAndProvision()` treats offline mode as a reason to DISMISS the gate, so an
    /// offline mode surviving a sign-out is a standing instruction to undo the gate we just raised.
    func test_raiseGate_disengagesOfflineMode() {
        var disengaged = 0
        let session = AuthSessionModel(disengageOffline: { disengaged += 1 })

        session.raiseGate()

        XCTAssertEqual(disengaged, 1, "raising the gate must drop offline mode")
    }

    /// THE CROSS-ACCOUNT LEAK GUARD, end to end. A pending invite is a bearer capability belonging to
    /// the account that captured it. If it survives sign-out, the next person to sign in on this
    /// device — a second parent on a shared phone, the next account on a test rig — is silently handed
    /// a stranger's invite and dropped into their join flow.
    ///
    /// Pinned HERE, on the gate, rather than only on the store: `raiseGate()` is the funnel every
    /// "the user is now out" path passes through, and the clearing has to stay wired to it. A test
    /// that only exercised `PendingInviteStore.clear()` would still pass with the call site deleted.
    func test_raiseGate_clearsAHeldInviteSoItCannotReachTheNextAccount() {
        PendingInviteStore.store(token: "account-a-invite", clickName: "A's Click", inviterName: "Ana")
        XCTAssertNotNil(PendingInviteStore.load(), "precondition: account A holds an invite")

        let session = AuthSessionModel()
        session.raiseGate()

        XCTAssertNil(PendingInviteStore.load(),
                     "account A's invite must not survive sign-out into account B's session")
    }

    /// The per-account published state is reset, so the next account never inherits the previous one's
    /// provisioning line or back-fill verdict.
    func test_raiseGate_leavesPerAccountStateIdle() {
        let session = AuthSessionModel()

        session.raiseGate()

        XCTAssertEqual(session.provisioning, .idle)
        XCTAssertEqual(session.rosterBackfill, .idle)
        XCTAssertFalse(session.isSecondaryDevice)
    }

    /// `hasLocalCaptureCache` is a read-only restore signal — wiring it must not change sign-out
    /// gate behaviour (and must not be confused with `engageOfflineIfPossible`).
    func test_raiseGate_ignoresLocalCaptureCacheClosure() {
        var cacheReads = 0
        let session = AuthSessionModel(hasLocalCaptureCache: {
            cacheReads += 1
            return true
        })

        session.raiseGate()

        XCTAssertEqual(session.gate, .signedOut)
        XCTAssertEqual(cacheReads, 0, "raiseGate must not consult the restore-cache signal")
    }
}
