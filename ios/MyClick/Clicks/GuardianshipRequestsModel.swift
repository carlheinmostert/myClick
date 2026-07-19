import Foundation

/// The narrow surface the guardianship-requests inbox depends on — exactly the three #339 RPCs it
/// needs to list pending co-guardianship requests for the caller's children and accept / decline one —
/// so the model is unit-testable with a fake instead of a live `SupabaseClient` (mirrors
/// `OptInApprovalApi`). `ApiClient` already implements all three, so the conformance adds nothing.
protocol GuardianshipRequestApi: Sendable {
    func listGuardianshipRequestsForMe() async throws -> [GuardianshipRequestRow]
    func acceptGuardianshipRequest(requestID: UUID) async throws
    func declineGuardianshipRequest(requestID: UUID) async throws
}

extension ApiClient: GuardianshipRequestApi {}

/// The CANONICAL GUARDIAN'S ACCEPT INBOX (#339): the pending requests from second guardians asking to
/// co-guardian a child the caller already guards. When a guardian on another account hit the
/// duplicate-child nudge in some Click and chose "Join as co-guardian," a `request_guardianship` landed
/// here. Accepting grants them co-guardianship of the EXISTING record (riding the existing key
/// distribution server-side — no duplicate Person record is ever minted, which is the whole point of
/// #339). Declining closes the request without adding them.
///
/// Account-scoped, NOT Click-scoped: `list_guardianship_requests_for_me` returns requests across every
/// child the caller guards, so it cannot hang off one Click's detail screen.
///
/// It hangs off MY FAMILY instead — `GuardianshipRequestsSection` renders inline at the top of
/// `RosterListView`, and the count becomes the attention badge on the hub's My Family row
/// (`ActionableCountsModel.coGuardianRequests`, which is account-scoped for the same reason). That is the
/// inline-queue doctrine the other approval queues follow (see `PendingQueuesSection`): the queue lives at
/// the top of the list holding the records it decides about, and the call-site row wears the badge. An
/// earlier note here said this lived "on the Clicks hub" — it meant `ClicksListView`, the standalone
/// manage-Clicks screen `MyClicksHubView` retired, which is precisely how this inbox became unreachable.
///
/// Fail-loud throughout (CLAUDE.md "no silent fallbacks"): a failed list lands in `.failed`; a failed
/// accept / decline surfaces a message and leaves the row in place. On SUCCESS the row drops AND a brief
/// confirmation banner is shown so the guardian sees it took (mirrors `PendingApprovalsModel`, #338).
@MainActor
final class GuardianshipRequestsModel: ObservableObject {
    enum State: Equatable {
        case loading
        case loaded([GuardianshipRequestRow])
        case failed(String)
    }

    @Published private(set) var state: State = .loading
    /// The request currently being accepted or declined (its row shows a spinner + disables its
    /// buttons), or `nil` when none is in flight. One at a time keeps the UI honest.
    @Published private(set) var working: UUID?
    /// A failed accept / decline fails loud here — surfaced as an alert by the view, cleared on dismiss.
    @Published var actionFailure: String?
    /// A SUCCESS confirmation: a brief founder-voice line the view shows so the guardian sees the
    /// accept/decline took (the row also drops). Cleared by the view after it's shown, or on the next action.
    @Published var actionConfirmation: String?

    private let api: GuardianshipRequestApi

    init(api: GuardianshipRequestApi = Backend.api) {
        self.api = api
    }

    /// The current rows (empty when none / not loaded), so the host can hide the whole section when
    /// there's nothing pending (the inbox adds no noise when empty).
    var rows: [GuardianshipRequestRow] {
        if case .loaded(let rows) = state { return rows }
        return []
    }

    /// Whether there's anything to show — the host renders the section only when this is true OR a load
    /// is in flight / failed (so an error is still surfaced), never an empty "no requests" block on the
    /// hub for the common case of zero requests.
    var hasContent: Bool {
        switch state {
        case .loading, .failed: return true
        case .loaded(let rows): return !rows.isEmpty
        }
    }

    /// Load the caller's pending co-guardianship requests (guardianship-gated server-side). Fails loud
    /// into `.failed`.
    func load() async {
        state = .loading
        do {
            let rows = try await api.listGuardianshipRequestsForMe()
            state = .loaded(rows)
        } catch {
            state = .failed("Couldn't load who's asking to co-guardian. Check your connection and try again.")
        }
    }

    /// Accept one request: the requester becomes a co-guardian of the existing record (group-key
    /// distribution is handled server-side). On success the row drops and a confirmation is shown.
    func accept(_ requestID: UUID) async {
        await run(requestID, confirmation: "Done — they're a co-guardian now.") {
            try await self.api.acceptGuardianshipRequest(requestID: requestID)
        }
    }

    /// Decline one request: the requester is NOT added; the request is closed. On success the row drops
    /// and a confirmation is shown.
    func decline(_ requestID: UUID) async {
        await run(requestID, confirmation: "Declined — they weren't added.") {
            try await self.api.declineGuardianshipRequest(requestID: requestID)
        }
    }

    /// Shared accept/decline runner: one-at-a-time guard, fail-loud, drop-on-success WITH a visible
    /// confirmation. Both actions share the exact same bookkeeping (only the RPC + confirmation copy
    /// differ), so they funnel through here (mirrors `PendingApprovalsModel.run`).
    private func run(_ requestID: UUID, confirmation: String, _ action: @escaping () async throws -> Void) async {
        guard working == nil else { return }
        working = requestID
        actionConfirmation = nil
        defer { working = nil }
        do {
            try await action()
            if case .loaded(var rows) = state {
                rows.removeAll { $0.requestID == requestID }
                state = .loaded(rows)
            }
            actionConfirmation = confirmation
            Haptics.tap()
        } catch {
            actionFailure = "Couldn't update that right now. It's still waiting — try again in a moment."
        }
    }
}
