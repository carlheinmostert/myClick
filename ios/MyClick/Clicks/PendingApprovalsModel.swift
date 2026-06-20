import Foundation

/// The narrow admin-side approvals surface the approvals model depends on — exactly the three family-8
/// / family-4 RPCs it needs to list pending opt-ins and approve / reject one — so the model is
/// unit-testable with a fake instead of a live `SupabaseClient` (mirrors `MembershipAdminApi`).
/// `ApiClient` already implements all three, so the conformance adds nothing to its behaviour.
///
/// Unlike the admit flow, approval needs NO client crypto: the guardian already wrote the child's
/// `.group` content-key wrap under this Click's group key at opt-in time (PROTOCOL.md §6.3). Approval
/// is purely the admin-domain flip that lets the roster fetch return the (already-wrapped) child —
/// `approve_optin` only changes the opt-in's state; the cryptographic grant already exists. So this
/// model is a plain list + approve/reject, with no `CryptoCore` dependency.
protocol OptInApprovalApi: Sendable {
    func getPendingApprovals(clickID: UUID) async throws -> [PendingApprovalRow]
    func approveOptin(optinID: UUID) async throws
    func rejectOptin(optinID: UUID, reason: String?) async throws
}

extension ApiClient: OptInApprovalApi {}

/// The model behind `ClickDetailView`'s admin "Pending approvals" section — the admin half of the
/// two-sided opt-in grant (data-model.md §7.5 / §7.9). It lists the children a guardian has asked to
/// bring into THIS Click and waits for the admin to approve (the child enters the recognition roster)
/// or reject (the request is declined) each one.
///
/// Each pending row carries the person's `displayName` (it IS available on `PendingApprovalRow`), so —
/// unlike the pending-members admit queue, which has no member name yet — the approvals list shows the
/// child's real name. That matters: an admin approving recognition for a named child is making an
/// informed call, not rubber-stamping an opaque id.
///
/// Fail-loud throughout (CLAUDE.md "no silent fallbacks"): a failed list lands in `.failed`; a failed
/// approve / reject surfaces a message and leaves the row in place so the admin sees it didn't take.
@MainActor
final class PendingApprovalsModel: ObservableObject {
    enum State: Equatable {
        case loading
        case loaded([PendingApprovalRow])
        case failed(String)
    }

    @Published private(set) var state: State = .loading
    /// The opt-in currently being approved or rejected (its row shows a spinner + disables its
    /// buttons), or `nil` when none is in flight. One at a time keeps the UI honest.
    @Published private(set) var working: UUID?
    /// A failed approve / reject fails loud here — surfaced as an alert by the view, cleared on dismiss.
    @Published var actionFailure: String?

    private let clickID: UUID
    private let api: OptInApprovalApi

    init(clickID: UUID, api: OptInApprovalApi = Backend.api) {
        self.clickID = clickID
        self.api = api
    }

    /// Load the Click's pending opt-ins (admin-gated server-side). Fails loud into `.failed`.
    func load() async {
        state = .loading
        do {
            state = .loaded(try await api.getPendingApprovals(clickID: clickID))
        } catch {
            state = .failed("Couldn't load who's waiting for approval. Check your connection and try again.")
        }
    }

    /// Approve one opt-in: the child enters the Click's recognition roster (the guardian already wrote
    /// the `.group` wrap at opt-in, so no crypto here — `approve_optin` flips the state and the roster
    /// fetch starts returning the already-wrapped child). On success the row drops from the list.
    func approve(_ optinID: UUID) async {
        await run(optinID) { try await self.api.approveOptin(optinID: optinID) }
    }

    /// Reject one opt-in: the request is declined; the child does NOT enter the roster. On success the
    /// row drops from the list. (A reason is omitted here — the admin's decline is enough; a reason
    /// field is a later refinement.)
    func reject(_ optinID: UUID) async {
        await run(optinID) { try await self.api.rejectOptin(optinID: optinID, reason: nil) }
    }

    /// Shared approve/reject runner: one-at-a-time guard, fail-loud, drop-on-success. Both actions
    /// share the exact same bookkeeping (only the RPC differs), so they funnel through here.
    private func run(_ optinID: UUID, _ action: @escaping () async throws -> Void) async {
        guard working == nil else { return }
        working = optinID
        defer { working = nil }
        do {
            try await action()
            if case .loaded(var rows) = state {
                rows.removeAll { $0.optinID == optinID }
                state = .loaded(rows)
            }
            Haptics.tap()
        } catch {
            actionFailure = "Couldn't update that right now. It's still waiting — try again in a moment."
        }
    }
}
