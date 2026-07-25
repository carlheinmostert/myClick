import XCTest
@testable import MyClick

/// Pins the durable pending-invite store's four load-bearing behaviours: it survives, it expires, it
/// clears on sign-out, and it clears on a successful join.
///
/// The clear-on-sign-out case is the one that matters most and is the reason this file exists. A held
/// invite is a bearer capability scoped to the account that captured it; if it outlives a sign-out,
/// the next account to sign in on the device inherits it and is dropped into a stranger's join flow.
/// That is a cross-account leak, it is silent, and it only became reachable at all once sign-out
/// started re-arming the gate — so there is no history of anyone having noticed it. It gets a test.
///
/// Runs against the REAL Keychain: `SimulatorDevStoreKeys.isActive` is false under XCTest, so the
/// simulator shim inside the store is bypassed and these exercise the shipping path.
final class PendingInviteStoreTests: XCTestCase {

    override func setUp() {
        super.setUp()
        PendingInviteStore.clear()
    }

    override func tearDown() {
        PendingInviteStore.clear()
        super.tearDown()
    }

    // MARK: - Survival

    func test_storedInvite_isReadBackWithItsLinkCarriedNames() {
        PendingInviteStore.store(token: "token-abc", clickName: "Greenfield 3B", inviterName: "Kakak")

        let loaded = PendingInviteStore.load()

        XCTAssertEqual(loaded?.token, "token-abc")
        XCTAssertEqual(loaded?.clickName, "Greenfield 3B")
        XCTAssertEqual(loaded?.inviterName, "Kakak")
    }

    /// An older token-only link carries neither name. Both must survive as nil rather than becoming
    /// empty strings, because every consumer branches on nil to pick its name-free copy.
    func test_storedInvite_withNoLinkCarriedNames_readsBackAsNilNotEmptyStrings() {
        PendingInviteStore.store(token: "token-only", clickName: nil, inviterName: nil)

        let loaded = PendingInviteStore.load()

        XCTAssertEqual(loaded?.token, "token-only")
        XCTAssertNil(loaded?.clickName)
        XCTAssertNil(loaded?.inviterName)
    }

    /// Last one wins: tapping a second invite replaces the first rather than queueing behind it.
    func test_storingASecondInvite_replacesTheFirst() {
        PendingInviteStore.store(token: "first", clickName: "Click One", inviterName: "Ana")
        PendingInviteStore.store(token: "second", clickName: "Click Two", inviterName: "Bo")

        let loaded = PendingInviteStore.load()

        XCTAssertEqual(loaded?.token, "second")
        XCTAssertEqual(loaded?.clickName, "Click Two")
    }

    func test_loadWithNothingHeld_isNil() {
        XCTAssertNil(PendingInviteStore.load())
    }

    // MARK: - Expiry

    func test_freshInvite_isNotExpired() {
        let invite = makeInvite(capturedAt: Date())
        XCTAssertFalse(PendingInviteStore.isExpired(invite, now: Date()))
    }

    /// Just inside the window — one minute short of seven days — is still live. Pins the boundary from
    /// below so a sign flip or an off-by-a-day in `lifetime` cannot pass unnoticed.
    func test_invite_justUnderTheLifetime_isNotExpired() {
        let now = Date()
        let invite = makeInvite(capturedAt: now.addingTimeInterval(-PendingInviteStore.lifetime + 60))

        XCTAssertFalse(PendingInviteStore.isExpired(invite, now: now))
    }

    /// Exactly at the lifetime is expired — the comparison is `>=`, so the boundary is closed.
    func test_invite_exactlyAtTheLifetime_isExpired() {
        let now = Date()
        let invite = makeInvite(capturedAt: now.addingTimeInterval(-PendingInviteStore.lifetime))

        XCTAssertTrue(PendingInviteStore.isExpired(invite, now: now))
    }

    func test_invite_pastTheLifetime_isExpired() {
        let now = Date()
        let invite = makeInvite(capturedAt: now.addingTimeInterval(-PendingInviteStore.lifetime - 1))

        XCTAssertTrue(PendingInviteStore.isExpired(invite, now: now))
    }

    /// A capture timestamp in the FUTURE counts as expired. Without this, a device whose clock is
    /// wound back after an invite is captured holds that invite forever, because the elapsed interval
    /// never reaches the lifetime. Fail closed on an impossible timestamp.
    func test_invite_capturedInTheFuture_isExpired() {
        let now = Date()
        let invite = makeInvite(capturedAt: now.addingTimeInterval(3600))

        XCTAssertTrue(PendingInviteStore.isExpired(invite, now: now))
    }

    /// The lifetime tracks the server's 7-day invite expiry default
    /// (`0061_create_invite_member_gated.sql`). If one moves, the other has to be considered.
    func test_lifetime_isSevenDays() {
        XCTAssertEqual(PendingInviteStore.lifetime, 7 * 24 * 60 * 60)
    }

    /// End-to-end: an aged-out invite is not merely reported as expired, it is DROPPED by the read
    /// that noticed — so the stale bearer token stops existing rather than lingering.
    func test_load_dropsAnExpiredInvite_ratherThanReturningIt() {
        let longAgo = Date().addingTimeInterval(-PendingInviteStore.lifetime - 60)
        PendingInviteStore.store(token: "stale", clickName: "Old Click", inviterName: "Ana", capturedAt: longAgo)

        XCTAssertNil(PendingInviteStore.load(), "an expired invite must not be handed back")
        XCTAssertNil(PendingInviteStore.load(), "and the first read must have cleared it")
    }

    // MARK: - Clearing

    /// THE CROSS-ACCOUNT LEAK GUARD. `AuthSessionModel.raiseGate()` calls `clear()` on every sign-out;
    /// this pins the half of that contract the store owns. If it regresses, account B signs in on this
    /// device and is handed account A's pending invite.
    func test_clear_removesTheHeldInvite() {
        PendingInviteStore.store(token: "account-a-invite", clickName: "A's Click", inviterName: "Ana")
        XCTAssertNotNil(PendingInviteStore.load(), "precondition: an invite is held")

        PendingInviteStore.clear()

        XCTAssertNil(PendingInviteStore.load(), "a held invite must not survive a sign-out")
    }

    /// Clearing nothing is not an error — sign-out runs on every account, most of which never tapped
    /// an invite, so the no-op path is the common one.
    func test_clear_withNothingHeld_isANoOp() {
        PendingInviteStore.clear()
        PendingInviteStore.clear()
        XCTAssertNil(PendingInviteStore.load())
    }

    // MARK: - Helpers

    private func makeInvite(capturedAt: Date) -> PendingInviteStore.PendingInvite {
        PendingInviteStore.PendingInvite(token: "t",
                                         clickName: nil,
                                         inviterName: nil,
                                         capturedAt: capturedAt)
    }
}

/// The gate's invited-newcomer headline. Pure string logic, but user-facing at the single highest-stakes
/// moment in the product — the first screen a person invited into someone else's Click ever sees — and
/// every input is optional, server-blind, and attacker-adjacent (the names ride in the link's query).
final class SignInGateInviteHeadlineTests: XCTestCase {

    func test_bothNames_areNamed() {
        XCTAssertEqual(
            SignInGateContent.inviteHeadline(inviterName: "Kakak", clickName: "Greenfield 3B"),
            "Kakak invited you to Greenfield 3B.")
    }

    func test_inviterOnly_namesTheInviter() {
        XCTAssertEqual(
            SignInGateContent.inviteHeadline(inviterName: "Kakak", clickName: nil),
            "Kakak invited you.")
    }

    func test_clickOnly_namesTheClick() {
        XCTAssertEqual(
            SignInGateContent.inviteHeadline(inviterName: nil, clickName: "Greenfield 3B"),
            "You've been invited to Greenfield 3B.")
    }

    /// A token-only link (the old link shape) carries no names at all.
    func test_neitherName_fallsBackToTheNameFreeForm() {
        XCTAssertEqual(
            SignInGateContent.inviteHeadline(inviterName: nil, clickName: nil),
            "You've been invited to a Click.")
    }

    /// Blank and whitespace-only values must degrade to the name-free form, never render as
    /// "  invited you." with nothing in front of it.
    func test_blankNames_degradeAsIfAbsent() {
        XCTAssertEqual(
            SignInGateContent.inviteHeadline(inviterName: "   ", clickName: ""),
            "You've been invited to a Click.")
        XCTAssertEqual(
            SignInGateContent.inviteHeadline(inviterName: "\n\t", clickName: "Greenfield 3B"),
            "You've been invited to Greenfield 3B.")
    }

    /// Names are trimmed, so a link with padded values still reads as a sentence.
    func test_paddedNames_areTrimmed() {
        XCTAssertEqual(
            SignInGateContent.inviteHeadline(inviterName: "  Kakak  ", clickName: "  Greenfield 3B  "),
            "Kakak invited you to Greenfield 3B.")
    }
}
