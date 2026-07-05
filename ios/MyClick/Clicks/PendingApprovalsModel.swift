import Foundation

/// The narrow admin-side approvals surface the approvals model depends on — exactly the three family-8
/// / family-4 RPCs it needs to list pending opt-ins and approve / reject one — so the model is
/// unit-testable with a fake instead of a live `SupabaseClient` (mirrors `MembershipAdminApi`).
/// `ApiClient` already implements all three, so the conformance adds nothing to its behaviour.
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
/// **The child's name is E2EE at rest (migration 0020/0022).** The queue read returns the name as
/// ciphertext (sealed under the person's content key) PLUS the `.group` content-key wrap + its version
/// the admin uses to recover the content key (the admin is a Click member, so holds the group key) and
/// decrypt the name on-device. After the load, `resolveNames()` decrypts each pending child's name;
/// the row reads it via `displayName(forOptin:)`. FAIL-CLOSED: a name that can't be decrypted shows no
/// text rather than the server's non-PII placeholder — the admin sees a name they're entitled to, or
/// nothing, never a wrong stub. (This fixes the regression where the queue showed the "Person <stub>"
/// placeholder after the names slice.)
///
/// Fail-loud throughout (CLAUDE.md "no silent fallbacks"): a failed list lands in `.failed`; a failed
/// approve / reject surfaces a message and leaves the row in place so the admin sees it didn't take. On
/// SUCCESS the row drops AND a brief confirmation banner is shown so the admin sees it took (#338 — the
/// approve previously appeared to "do nothing").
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
    /// A SUCCESS confirmation (#338): a brief founder-voice line the view shows so the admin sees the
    /// approve/reject took (the row also drops). Cleared by the view after it's shown, or on the next action.
    @Published var actionConfirmation: String?
    /// Decrypted pending-child names per opt-in id, filled by `resolveNames()` after a load. An opt-in
    /// absent here has no resolvable name (fail-closed); the row shows no name text.
    @Published private(set) var resolvedNames: [UUID: String] = [:]

    private let clickID: UUID
    private let api: OptInApprovalApi
    /// Decrypt one pending row's child-name ciphertext on-device (via the Click group key → content
    /// key), or `nil` (fail-closed). Default wires `CryptoCore.openPendingApprovalName`.
    private let decryptName: (PendingApprovalRow) async -> String?

    init(clickID: UUID,
         api: OptInApprovalApi = Backend.api,
         decryptName: ((PendingApprovalRow) async -> String?)? = nil) {
        self.clickID = clickID
        self.api = api
        let clickIDForDecrypt = clickID
        self.decryptName = decryptName ?? { row in
            let nameBytes = row.displayNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            let wrapBytes = row.wrappedContentKeyBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openPendingApprovalName(
                nameCiphertext: nameBytes,
                wrappedContentKey: wrapBytes,
                groupKeyVersionID: row.groupKeyVersionID,
                inClick: clickIDForDecrypt)
        }
    }

    /// Load the Click's pending opt-ins (admin-gated server-side), then decrypt each child's name on
    /// device. Fails loud into `.failed`.
    func load() async {
        state = .loading
        do {
            let rows = try await api.getPendingApprovals(clickID: clickID)
            await resolveNames(rows)
            state = .loaded(rows)
        } catch {
            state = .failed("Couldn't load who's waiting for approval. Check your connection and try again.")
        }
    }

    /// Decrypt every pending child's name on-device (via the Click group key → content key). Fail-closed:
    /// a name that can't be opened is absent from the map and the row shows no text (never a leaked stub).
    private func resolveNames(_ rows: [PendingApprovalRow]) async {
        var resolved: [UUID: String] = [:]
        for row in rows {
            if let name = await decryptName(row) { resolved[row.optinID] = name }
        }
        resolvedNames = resolved
    }

    /// The decrypted pending-child name for an opt-in, or `nil` (fail-closed). The row reads this; an
    /// absent name shows no text rather than the server's non-PII placeholder.
    func displayName(forOptin optinID: UUID) -> String? {
        resolvedNames[optinID]
    }

    /// How many opt-ins are waiting for approval — the call-site row's `[count]` AND its attention badge
    /// (a pending approval is an action the admin owes). `0` while loading / failed (the row is hidden).
    var count: Int {
        if case .loaded(let rows) = state { return rows.count }
        return 0
    }

    /// Approve one opt-in: the child enters the Click's recognition roster (the guardian already wrote
    /// the `.group` wrap at opt-in, so no crypto here — `approve_optin` flips the state and the roster
    /// fetch starts returning the already-wrapped child). On success the row drops from the list and a
    /// confirmation is shown.
    func approve(_ optinID: UUID) async {
        let name = resolvedNames[optinID]
        await run(optinID, confirmation: Self.approvedMessage(name: name)) {
            try await self.api.approveOptin(optinID: optinID)
        }
    }

    /// Reject one opt-in: the request is declined; the child does NOT enter the roster. On success the
    /// row drops from the list and a confirmation is shown. (A reason is omitted here — the admin's
    /// decline is enough; a reason field is a later refinement.)
    func reject(_ optinID: UUID) async {
        let name = resolvedNames[optinID]
        await run(optinID, confirmation: Self.rejectedMessage(name: name)) {
            try await self.api.rejectOptin(optinID: optinID, reason: nil)
        }
    }

    /// Shared approve/reject runner: one-at-a-time guard, fail-loud, drop-on-success WITH a visible
    /// confirmation. Both actions share the exact same bookkeeping (only the RPC + confirmation copy
    /// differ), so they funnel through here. The #338 fix lives here: on success we (a) remove the row
    /// so the queue visibly updates, and (b) set a confirmation line so the admin sees it took — the
    /// approve no longer appears to "do nothing".
    private func run(_ optinID: UUID, confirmation: String, _ action: @escaping () async throws -> Void) async {
        guard working == nil else { return }
        do {
            try ClicksHubFreshnessGate.requireFreshForAdmin(action: "approve or reject a recognition request")
        } catch {
            actionFailure = error.localizedDescription
            return
        }
        working = optinID
        actionConfirmation = nil   // clear any prior confirmation while this action is in flight
        defer { working = nil }
        do {
            try await action()
            if case .loaded(var rows) = state {
                rows.removeAll { $0.optinID == optinID }
                state = .loaded(rows)
            }
            resolvedNames[optinID] = nil   // drop the resolved name too; the row is gone
            actionConfirmation = confirmation
            Haptics.tap()
        } catch {
            actionFailure = "Couldn't update that right now. It's still waiting — try again in a moment."
        }
    }

    /// Founder-voice success copy. Names the child when we decrypted their name; falls back to neutral
    /// "This person" when fail-closed (we never show a stub).
    static func approvedMessage(name: String?) -> String {
        if let name, !name.isEmpty { return "\(name) is in — they're now recognised in this Click." }
        return "Approved — they're now recognised in this Click."
    }

    static func rejectedMessage(name: String?) -> String {
        if let name, !name.isEmpty { return "\(name)'s request was declined." }
        return "Declined — the request was turned down."
    }
}
