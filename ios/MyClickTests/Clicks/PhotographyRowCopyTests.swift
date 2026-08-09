import XCTest
@testable import MyClick

/// The MEMBER photographer row's four states — copy and action.
///
/// This section had no tests at all while it was a `Toggle`, which is part of why it could ship a
/// control that sprang back on tap, went dead in the one state it could not express, and resisted both
/// the rig and assistive activation. The copy is now a pure mapping, so the four states are assertable
/// without a simulator and the words cannot drift silently.
///
/// Note what is NOT tested here: `photographyState` itself, which is unchanged and still three-state.
/// Declined is deliberately not a fourth case on that enum (see `ClickMembersModel.photographyState`
/// for that argument) — it is `.off` plus the stamp, and this mapping is where the four-way split
/// lives.
final class PhotographyRowCopyTests: XCTestCase {

    private func copy(canCapture: Bool,
                      _ requestState: CaptureRequestState) -> ClickDetailPhotographySection.MemberPhotographyCopy {
        ClickDetailPhotographySection.memberPhotographyCopy(canCapture: canCapture,
                                                            requestState: requestState)
    }

    // MARK: - The four states

    func test_neverAsked_offersToAsk_withNoCaption() {
        let c = copy(canCapture: false, .none)

        XCTAssertEqual(c.state, "Not a photographer")
        XCTAssertEqual(c.button, "Ask to be a photographer")
        XCTAssertEqual(c.action, .ask)
        XCTAssertNil(c.caption, "nobody has looked at this yet, so there is nothing to explain")
    }

    func test_awaiting_saysWhoItIsWaitingOn_andOffersTheWayOut() {
        let c = copy(canCapture: false, .requested)

        XCTAssertEqual(c.state, "Waiting for an admin")
        XCTAssertEqual(c.button, "Cancel request")
        XCTAssertEqual(c.action, .cancel)
        XCTAssertNil(c.caption,
                     "the state label already says it — a caption repeating it would be noise")
    }

    func test_photographer_carriesTheEmailDisclosurePermanently() {
        let c = copy(canCapture: true, .approved)

        XCTAssertEqual(c.state, "Photographer")
        XCTAssertEqual(c.button, "Relinquish photographer access")
        XCTAssertEqual(c.action, .relinquish)
        XCTAssertEqual(c.caption, "Your account email is written into every photo you take here.",
                       "the disclosure stays up for as long as the role is held, not only at consent")
    }

    func test_declined_saysSo_andStillLetsThemAskAgain() {
        let c = copy(canCapture: false, .declined)

        XCTAssertEqual(c.state, "Not a photographer")
        XCTAssertEqual(c.button, "Ask to be a photographer")
        XCTAssertEqual(c.action, .ask)
        XCTAssertEqual(c.caption, "An admin declined.",
                       "a decline used to render identically to never-asked — the member could not tell "
                       + "'nobody has looked' from 'someone looked and said no'")
    }

    // MARK: - The relationships that matter

    /// Never-asked and declined share a button ON PURPOSE — asking again is asking — and differ only in
    /// whether anything explains the previous answer. If someone splits these labels later, this says why.
    func test_neverAskedAndDeclined_shareOneButton_andDifferOnlyInTheCaption() {
        let never = copy(canCapture: false, .none)
        let declined = copy(canCapture: false, .declined)

        XCTAssertEqual(never.button, declined.button)
        XCTAssertEqual(never.action, declined.action)
        XCTAssertEqual(never.state, declined.state)
        XCTAssertNotEqual(never.caption, declined.caption)
    }

    /// A self-granted admin who later loses admin still reads as a photographer — the grant is what the
    /// row is about, not how it was obtained.
    func test_selfGranted_readsAsPhotographer() {
        XCTAssertEqual(copy(canCapture: true, .selfGranted).action, .relinquish)
        XCTAssertEqual(copy(canCapture: true, .selfGranted).state, "Photographer")
    }

    /// THE SHAPE THAT WAS MINTABLE IN REAL DATA. Until migration 0099, `leave_click` and `remove_member`
    /// cleared `can_capture` without resetting the stamp, so a left-then-rejoined member carried
    /// `approved` with no grant. 0099 fixed both exits and backfilled, so it is no longer mintable — but
    /// the derivation stays TOTAL, and a member in that shape must still be offered a way forward rather
    /// than shown a row with no control at all.
    func test_approvedStampWithNoGrant_stillOffersAWayForward() {
        let c = copy(canCapture: false, .approved)

        XCTAssertEqual(c.action, .ask, "never render nothing — the member must be able to act")
        XCTAssertEqual(c.state, "Not a photographer")
    }

    // MARK: - Accessibility identifiers

    /// The id travels WITH the action so the two cannot drift. An identifier whose meaning silently
    /// changes under a driver is worse than no identifier.
    func test_eachActionCarriesItsOwnIdentifier() {
        XCTAssertEqual(ClickDetailPhotographySection.MemberPhotographyAction.ask.accessibilityIdentifier,
                       "photography-ask")
        XCTAssertEqual(ClickDetailPhotographySection.MemberPhotographyAction.cancel.accessibilityIdentifier,
                       "photography-cancel-request")
        XCTAssertEqual(ClickDetailPhotographySection.MemberPhotographyAction.relinquish.accessibilityIdentifier,
                       "photography-relinquish")
    }

    /// `photography-cancel-request` is REUSED from the old separate Cancel button rather than renamed.
    /// It already meant exactly this, and keeping it means the one identifier anything might have been
    /// driving still points at the same action after the control moved into the trailing slot.
    func test_cancelKeepsItsExistingIdentifier() {
        XCTAssertEqual(copy(canCapture: false, .requested).action.accessibilityIdentifier,
                       "photography-cancel-request")
    }

    // MARK: - Copy discipline

    /// Every button label is sentence case, matching every other button in the app ("Remove admin",
    /// "Make admin", "Try again"). Cheap guard against a Title Case label creeping in.
    func test_everyButtonLabelIsSentenceCase() {
        let all = [copy(canCapture: false, .none),
                   copy(canCapture: false, .requested),
                   copy(canCapture: true, .approved),
                   copy(canCapture: false, .declined)]
        for c in all {
            let words = c.button.split(separator: " ").dropFirst()
            for word in words {
                XCTAssertEqual(word.first, word.first?.lowercased().first,
                               "'\(c.button)' should be sentence case")
            }
        }
    }

    /// No member-facing string may name a switch — the member's row has a button, and copy that points
    /// at a control the reader cannot see is the defect this change exists to remove.
    func test_noMemberCopyNamesASwitch() {
        let all = [copy(canCapture: false, .none),
                   copy(canCapture: false, .requested),
                   copy(canCapture: true, .approved),
                   copy(canCapture: false, .declined)]
        for c in all {
            for text in [c.state, c.button, c.caption].compactMap({ $0 }) {
                XCTAssertFalse(text.lowercased().contains("switch"),
                               "member copy must not name a switch: '\(text)'")
                XCTAssertFalse(text.lowercased().contains("toggle"),
                               "member copy must not name a toggle: '\(text)'")
            }
        }
    }
}
