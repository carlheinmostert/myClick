import XCTest
@testable import MyClick

/// A39 — the three things that make the cross-account handover safe, and the two pieces of copy that
/// must never name an address.
///
/// The handover is a NAMED EXCEPTION to the rule `PendingInviteStoreTests` exists to defend: a pending
/// invite is a per-ACCOUNT bearer capability and must not outlive the session that captured it. This
/// file is what stops that exception widening by accident. It pins the bound (one-shot), the window,
/// and — most importantly — that the ORDINARY slot's rule is untouched, because the exception is only
/// defensible while it stays a separate slot rather than a softening of the original one.
///
/// Runs against the REAL Keychain, like its sibling.
final class OrganisationInviteHandoverTests: XCTestCase {

    override func setUp() {
        super.setUp()
        PendingOrganisationInviteStore.clear()
        PendingOrganisationInviteStore.clearHandover()
    }

    override func tearDown() {
        PendingOrganisationInviteStore.clear()
        PendingOrganisationInviteStore.clearHandover()
        super.tearDown()
    }

    // MARK: - The ordinary slot is unchanged

    func test_pendingSlot_survivesAndCarriesThePeekedOrganisationName() {
        PendingOrganisationInviteStore.store(token: "tok-1", organisationName: "Bellwood School")

        let loaded = PendingOrganisationInviteStore.load()

        XCTAssertEqual(loaded?.token, "tok-1")
        XCTAssertEqual(loaded?.organisationName, "Bellwood School")
    }

    /// THE INVARIANT THIS WHOLE FEATURE HAD TO NEGOTIATE WITH, asserted here so a future edit to the
    /// handover cannot quietly relax it. `AuthSessionModel.raiseGate()` clears the ORDINARY slot on
    /// every sign-out; the handover's defence is that it is a DIFFERENT slot, not that this rule has
    /// been softened.
    func test_clearingThePendingSlot_leavesTheHandoverStanding() {
        PendingOrganisationInviteStore.store(token: "tok-pending", organisationName: "Bellwood School")
        PendingOrganisationInviteStore.beginHandover(token: "tok-carried",
                                                     organisationName: "Bellwood School")

        PendingOrganisationInviteStore.clear()   // what raiseGate() does

        XCTAssertNil(PendingOrganisationInviteStore.load(),
                     "the ordinary pending slot must not survive a sign-out")
        XCTAssertEqual(PendingOrganisationInviteStore.peekHandover()?.token, "tok-carried",
                       "the deliberate handover is the one thing that does")
    }

    /// And the reverse: clearing the handover must not take the ordinary slot with it, or a user who
    /// abandons the offer loses the invitation they were already holding.
    func test_clearingTheHandover_leavesThePendingSlotStanding() {
        PendingOrganisationInviteStore.store(token: "tok-pending", organisationName: nil)
        PendingOrganisationInviteStore.beginHandover(token: "tok-carried", organisationName: nil)

        PendingOrganisationInviteStore.clearHandover()

        XCTAssertEqual(PendingOrganisationInviteStore.load()?.token, "tok-pending")
        XCTAssertNil(PendingOrganisationInviteStore.peekHandover())
    }

    // MARK: - The bound

    /// ONE-SHOT BY CONSTRUCTION. Reading the handover deletes it, so one sign-out carries one token and
    /// a second finds nothing. Without this the slot becomes a credential that follows the device
    /// around, which is exactly the shape the ordinary slot's rule forbids.
    func test_consumingTheHandover_returnsItOnceAndThenNothing() {
        PendingOrganisationInviteStore.beginHandover(token: "tok-carried",
                                                     organisationName: "Bellwood School")

        let first = PendingOrganisationInviteStore.consumeHandover()
        let second = PendingOrganisationInviteStore.consumeHandover()

        XCTAssertEqual(first?.token, "tok-carried")
        XCTAssertEqual(first?.organisationName, "Bellwood School")
        XCTAssertNil(second, "a second sign-out must not carry the same token again")
    }

    /// Peeking is for the gate, which only renders it. It must NOT consume, or the gate drawing itself
    /// would destroy the token before the user got through it.
    func test_peekingTheHandover_doesNotConsumeIt() {
        PendingOrganisationInviteStore.beginHandover(token: "tok-carried", organisationName: nil)

        _ = PendingOrganisationInviteStore.peekHandover()

        XCTAssertEqual(PendingOrganisationInviteStore.peekHandover()?.token, "tok-carried")
    }

    /// The window is much shorter than the ordinary slot's 14 days, deliberately: this is a journey in
    /// progress, not an invitation in storage, and nothing is lost when it lapses because the
    /// invitation is still in the invitee's inbox. Asserted as an ordering rather than a magic number,
    /// so the numbers can move and the relationship cannot.
    func test_theHandoverWindowIsFarShorterThanTheOrdinaryLifetime() {
        XCTAssertLessThan(PendingOrganisationInviteStore.handoverWindow,
                          PendingOrganisationInviteStore.lifetime)
        XCTAssertLessThanOrEqual(PendingOrganisationInviteStore.handoverWindow, 6 * 60 * 60,
                                 "a cross-account carry measured in hours is not a handover any more")
    }

    // MARK: - The refusal the offer hangs off

    /// The client keys on the STABLE TOKEN the RPC puts in its message, never on the sentence — the
    /// sentence is copy and will be rewritten. If this stops matching, the wrong-account card silently
    /// degrades to the generic `.failed` state with a Try again button that cannot ever work.
    func test_theWrongAddressRefusalIsRecognisedByItsStableToken() {
        struct ServerError: LocalizedError {
            let text: String
            var errorDescription: String? { text }
        }
        let refusal = ServerError(text: "accept_organisation_invitation: wrong_address — this invitation "
                                  + "was sent to a different address; ask the Organisation to invite you at a@b.test")

        XCTAssertTrue(OrganisationInviteViewModel.isWrongAddressRefusal(refusal))
    }

    /// Every OTHER refusal must fall through to `.failed`, which shows the server's own sentence. A
    /// classifier that swallowed the liveness refusals would offer a sign-out to somebody whose
    /// invitation had simply expired.
    func test_otherRefusalsAreNotTreatedAsAWrongAddress() {
        struct ServerError: LocalizedError {
            let text: String
            var errorDescription: String? { text }
        }
        for text in ["accept_organisation_invitation: invitation revoked",
                     "accept_organisation_invitation: invitation expired",
                     "accept_organisation_invitation: invitation fully used",
                     "accept_organisation_invitation: no_confirmed_address — this invitation was sent to a specific address"] {
            XCTAssertFalse(OrganisationInviteViewModel.isWrongAddressRefusal(ServerError(text: text)),
                           "misclassified as a wrong address: \(text)")
        }
    }

    // MARK: - The gate's copy

    /// The gate MAY name the Organisation. It is the one fact the peek hands to any link-holder already.
    func test_theGateHeadlineNamesTheOrganisationWhenItHasOne() {
        XCTAssertEqual(
            SignInGateContent.organisationInviteHeadline(organisationName: "Bellwood School"),
            "Finish joining Bellwood School.")
    }

    /// And degrades without it rather than rendering "Finish joining ." — same emptiness-guard the
    /// Click headline carries, for the same reason.
    func test_theGateHeadlineDegradesWhenTheNameIsMissingOrBlank() {
        let expected = "Finish joining the Organisation that invited you."
        XCTAssertEqual(SignInGateContent.organisationInviteHeadline(organisationName: nil), expected)
        XCTAssertEqual(SignInGateContent.organisationInviteHeadline(organisationName: ""), expected)
        XCTAssertEqual(SignInGateContent.organisationInviteHeadline(organisationName: "   \n"), expected)
    }

    /// AND IT NEVER NAMES AN ADDRESS. The gate is an unauthenticated screen on a device that has just
    /// been signed out — the exact place a forwarded link ends up — and the invited address is the one
    /// fact an addressed invitation keeps back. Asserted structurally: whatever is stored, no "@"
    /// reaches the headline.
    func test_theGateHeadlineNeverRendersAnAddress() {
        let headline = SignInGateContent.organisationInviteHeadline(
            organisationName: "Bellwood School")
        XCTAssertFalse(headline.contains("@"),
                       "the sign-in gate must never print the invited address: \(headline)")
    }
}
