import SwiftUI
import XCTest
@testable import MyClick

/// THE ORPHAN GUARD for the co-guardian accept inbox (#339).
///
/// The inbox shipped unreachable: `GuardianshipRequestsSection` was mounted on `ClicksListView`, the
/// standalone manage-Clicks screen that `MyClicksHubView` replaced in production. A second guardian could
/// SEND a `request_guardianship`, but the canonical guardian had no route to accept it — the two-sided
/// consent flow was broken end to end, reachable only from a DEBUG browse rig. Nothing tested that the
/// inbox was on screen, which is exactly why it went unnoticed.
///
/// These tests read the STATIC body type of each screen. A SwiftUI `body` is a compile-time composed
/// type — `List<Never, TupleView<(GuardianshipRequestsSection, Section<…>, …)>>` — so the name of every
/// statically-mounted subview appears in its type name. Nothing is instantiated and no environment is
/// touched, so the assertion is deterministic: delete the mount, or move it behind an `AnyView` erase,
/// and the type name loses the section and the test goes red.
///
/// What this DOESN'T prove: that the RPCs behind the inbox work, that a request can be accepted, or that
/// the co-guardian can then recognise the child. Those need the two-user staging rig — the
/// `guardianship_request` table has never held a row in production or staging.
final class CoGuardianInboxPlacementTests: XCTestCase {

    /// The composed body type of a screen, as the runtime names it. Every statically-mounted subview type
    /// appears in it, so `contains` is a mount assertion.
    private func bodyTypeName<V: View>(of view: V.Type) -> String {
        String(describing: V.Body.self)
    }

    func test_myFamilyMountsTheCoGuardianInbox() {
        let body = bodyTypeName(of: RosterListView.self)

        XCTAssertTrue(
            body.contains("GuardianshipRequestsSection"),
            """
            My Family (RosterListView) no longer mounts GuardianshipRequestsSection. \
            The canonical guardian has NO way to accept a co-guardian request — the two-sided consent \
            flow is broken end to end. Re-mount it at the top of the list; do not delete this test. \
            Body was: \(body)
            """)
    }

    func test_theInboxHasExactlyOneMount_notTheRetiredClicksList() {
        // The retired manage-Clicks screen must not carry it any more: two mounts means two loads, two
        // accept paths, and a future reader can't tell which one is the home.
        let retired = bodyTypeName(of: ClicksListView.self)

        XCTAssertFalse(
            retired.contains("GuardianshipRequestsSection"),
            """
            ClicksListView (retired in production by MyClicksHubView) mounts the co-guardian inbox again. \
            My Family is the one home for it. Body was: \(retired)
            """)
    }

    func test_inboxRowWearsTheSharedPendingApprovalLayout() {
        // Every other approval queue wears PendingApprovalRowLayout, which re-flows the name/actions pair
        // by FIT. The bespoke .bordered/.borderedProminent pair this replaced had no fallback, so at large
        // Dynamic Type sizes the labels hyphen-broke ("De-/cline") and overlapped the title.
        let body = bodyTypeName(of: GuardianshipRequestsSection.self)

        XCTAssertTrue(
            body.contains("PendingApprovalRowLayout"),
            """
            The co-guardian request row no longer wears the shared PendingApprovalRowLayout. Its actions \
            will hyphen-break at accessibility text sizes. Body was: \(body)
            """)
    }

    func test_hubFamilyRowAnnouncesOwedCoGuardianRequests() {
        // The badge on the hub's My Family row is the only cue that something is waiting inside My
        // Family. Its spoken equivalent must carry the same number — a silent badge is unreachable to
        // VoiceOver, which is the same class of failure this whole fix is about.
        let quiet = MyClicksHubView.familyRowAccessibilityLabel(
            enrolledPeopleCount: 3, coGuardianRequests: 0, isStale: false)
        let owed = MyClicksHubView.familyRowAccessibilityLabel(
            enrolledPeopleCount: 3, coGuardianRequests: 2, isStale: false)
        let stale = MyClicksHubView.familyRowAccessibilityLabel(
            enrolledPeopleCount: 3, coGuardianRequests: 2, isStale: true)

        XCTAssertFalse(quiet.contains("waiting on you"), "nothing owed must not announce a queue")
        XCTAssertTrue(owed.contains("2 co-guardian requests waiting on you"))
        XCTAssertTrue(stale.contains("last known"), "a stale count must be spoken as last-known (§9)")
        XCTAssertFalse(owed.contains("inflect"),
                       "markdown inflection is not resolved in a plain accessibility String")
    }
}
