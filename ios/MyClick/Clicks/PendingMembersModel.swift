import Foundation

/// The crypto seam the admit model depends on — distribute the Click's **current** group key to
/// a freshly-admitted member (PROTOCOL.md §6.2). Named as a one-method protocol so the model can
/// be unit-tested with a double instead of a live `CryptoCore` + Secure Enclave. `CryptoCore`
/// implements it (its `distributeCurrentGroupKey(toNewMember:inClick:)` seam), so the production
/// conformance adds nothing to its behaviour.
///
/// Not declared `Sendable` for the same reason as `RosterDecrypting`: `CryptoCore` (the
/// production conformer) is a reference type holding mutable key handles and is intentionally not
/// `Sendable`; it is used here exactly as the roster provider / enrolment writer use it.
protocol GroupKeyDistributing {
    /// Wrap the Click's current group key under the new member's identity public key and store
    /// the one wrap at the CURRENT version — no rotation (§6.2). Throws if the admin isn't
    /// bootstrapped, holds no group key for the Click, or the new member has no published key.
    /// EVERY throw must abort the admit — the caller must NOT flip the membership active when
    /// this fails, or it would activate a member who could decrypt nothing (a keyless member).
    func distributeCurrentGroupKey(toNewMember newMemberID: UUID, inClick clickID: UUID) async throws
}

extension CryptoCore: GroupKeyDistributing {}

/// The pending-members admit model behind `ClickDetailView`'s "Pending members" section.
///
/// It does two things, both admin-only:
///   * **lists** the accounts awaiting admission to a Click (`list_pending_members`, 0017);
///   * **admits** one, in the protocol-mandated order — *distribute the group key first, flip
///     the membership active second* (PROTOCOL.md §6.2). The distribution hands the admitted
///     member the Click's current group key (wrapped under their identity key); only then does
///     `admit_member` flip pending → active. If distribution fails, the admit is ABORTED and the
///     membership stays pending — we never activate a member who holds no group key and could
///     decrypt nothing (a "keyless member"). This ordering is the model's one load-bearing
///     invariant and is unit-tested.
///
/// Fail-loud throughout (CLAUDE.md "no silent fallbacks"): a failed list lands in `.failed`; a
/// failed admit surfaces a message and leaves the member in the pending list (the row is not
/// removed), so the admin sees it didn't take. Reached only through the narrow
/// `MembershipAdminApi` + `GroupKeyDistributing` seams, so the orchestration is testable with
/// fakes.
@MainActor
final class PendingMembersModel: ObservableObject {
    enum State: Equatable {
        case loading
        case loaded([PendingMemberRow])
        case failed(String)
    }

    @Published private(set) var state: State = .loading
    /// The account currently being admitted (its row shows a spinner + disables its Admit
    /// button), or `nil` when no admit is in flight. One at a time keeps the crypto ordering
    /// simple and the UI honest.
    @Published private(set) var admitting: UUID?
    /// The account currently being rejected (its row shows a spinner + disables its buttons), or
    /// `nil` when no reject is in flight. Tracked separately from `admitting` so a row knows which
    /// of its two actions is running; only one action runs at a time across the whole queue.
    @Published private(set) var rejecting: UUID?
    /// A failed admit OR reject fails loud here — surfaced as an alert by the view, cleared on dismiss.
    @Published var admitFailure: String?
    /// Decrypted pending-member display names per account id, filled by `resolveNames()` after a
    /// load. An account absent here has no resolvable name (fail-closed — a different admin than the
    /// inviter, or no name set); the row shows the neutral "New member ID …" stub instead.
    @Published private(set) var resolvedNames: [UUID: String] = [:]

    private let clickID: UUID
    private let api: MembershipAdminApi
    private let distributor: GroupKeyDistributing
    /// Decrypt one pending row's name ciphertext with the account's own Enclave identity key (the
    /// admitting admin is the inviter in beta, design §3.3), or `nil` (fail-closed). Default wires
    /// `CryptoCore.openPendingMemberName`. Injectable so a test resolves a seeded name without crypto.
    private let decryptName: (PendingMemberRow) async -> String?

    init(clickID: UUID,
         api: MembershipAdminApi = Backend.api,
         distributor: GroupKeyDistributing = Backend.crypto,
         decryptName: ((PendingMemberRow) async -> String?)? = nil) {
        self.clickID = clickID
        self.api = api
        self.distributor = distributor
        self.decryptName = decryptName ?? { row in
            let nameBytes = row.pendingNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? Backend.crypto.openPendingMemberName(nameBytes)
        }
    }

    /// Load the Click's pending-members queue (admin-gated server-side — a non-admin gets an
    /// empty list, which renders as "no one waiting"), then decrypt each pending member's name on
    /// device so the admin sees WHO they're admitting (#3 — a name, not a bare id). Fails loud into
    /// `.failed`.
    func load() async {
        state = .loading
        do {
            let rows = try await api.listPendingMembers(clickID: clickID)
            await resolveNames(rows)
            state = .loaded(rows)
        } catch {
            state = .failed("Couldn't load who's waiting to join. Check your connection and try again.")
        }
    }

    /// The NON-DESTRUCTIVE re-read — pull-to-refresh, return-to-foreground, and the background poll
    /// while an admin sits on the Members screen.
    ///
    /// Deliberately not `load()`. `load()` opens with `state = .loading`, and the "Waiting to be let in"
    /// section only renders `case .loaded(rows), !rows.isEmpty` while `count` returns 0 whenever it is
    /// not loaded — so polling `load()` would make the whole section vanish and reappear, and the red
    /// attention badge blink off and on, every single tick. It also drops to `.failed` on a transport
    /// error, which would blank a queue the admin can see over one lost packet.
    ///
    /// So: no loading state, no `.failed`, and the last-known rows survive a failed refresh. Same
    /// posture `ClickMembersModel.loadCaptureRequests()` already takes, and for the same reason.
    /// Change-guarded so a tick that finds nothing new publishes nothing.
    func refresh() async {
        guard let rows = try? await api.listPendingMembers(clickID: clickID) else { return }
        await resolveNames(rows)
        if case .loaded(let known) = state, known == rows { return }
        state = .loaded(rows)
    }

    /// True while an admit or reject is in flight — the poll skips a tick on this. Both of those drop
    /// the decided row locally on success, so a poll landing mid-write would re-add a row the admin has
    /// just cleared and then remove it again a moment later.
    var isBusy: Bool { admitting != nil || rejecting != nil }

    /// Decrypt every pending member's display name on-device (with the admin's own identity key — they
    /// are the inviter in beta). Fail-closed: a name that can't be opened (a different admin, no name
    /// set, a tampered ciphertext) is absent from the map and the row shows the neutral id-stub.
    private func resolveNames(_ rows: [PendingMemberRow]) async {
        var resolved: [UUID: String] = [:]
        for row in rows {
            if let name = await decryptName(row) { resolved[row.accountID] = name }
        }
        // Change-guarded: `refresh()` calls this on every poll tick, and republishing an identical map
        // would re-evaluate the section body for nothing.
        if resolvedNames != resolved { resolvedNames = resolved }
    }

    /// The decrypted pending-member name for an account, or `nil` (fail-closed). The row reads this;
    /// an absent name shows the neutral "New member ID …" stub rather than a leaked or wrong name.
    func displayName(forAccount accountID: UUID) -> String? {
        resolvedNames[accountID]
    }

    /// How many accounts are waiting to join — the call-site row's `[count]` AND its attention badge (a
    /// pending member is an action the admin owes). `0` while loading / failed (the row is hidden anyway).
    var count: Int {
        if case .loaded(let rows) = state { return rows.count }
        return 0
    }

    /// Admit a pending member — **distribute the group key, then flip the membership active**
    /// (PROTOCOL.md §6.2), in exactly that order. The distribution gives the new member the
    /// Click's current group key; only on its success do we call `admit_member`. If the
    /// distribution throws, we ABORT — `admit_member` is never reached, so the member stays
    /// pending rather than being activated without a key (fail-closed on the crypto step). On
    /// full success the row is dropped from the list locally and a fresh reload is left to the
    /// caller's `onChange` if it wants the authoritative count.
    func admit(_ accountID: UUID) async {
        guard admitting == nil, rejecting == nil else { return }   // one action at a time
        do {
            try ClicksHubFreshnessGate.requireFreshForAdmin(action: "admit a member")
        } catch {
            admitFailure = error.localizedDescription
            return
        }
        admitting = accountID
        defer { admitting = nil }
        do {
            // 1. CRYPTO FIRST: hand the new member the current group key (§6.2). A throw here
            //    aborts before any state flip — we must never admit a keyless member.
            try await distributor.distributeCurrentGroupKey(toNewMember: accountID, inClick: clickID)
            // 2. ONLY THEN flip the membership pending → active.
            try await api.admitMember(clickID: clickID, accountID: accountID)
            NotifKeyCacheRefresher.scheduleRefresh()
            // Drop the admitted member from the local queue so the section updates immediately.
            if case .loaded(var rows) = state {
                rows.removeAll { $0.accountID == accountID }
                state = .loaded(rows)
            }
            resolvedNames[accountID] = nil   // drop the resolved name too; the row is gone
            Haptics.tap()
        } catch {
            // Fail loud, leave the member in the pending list (the admit did NOT take). The
            // distribute-failed and admit-failed cases land here identically: in both, the
            // member is still pending, so the admin can retry.
            admitFailure = "Couldn't admit this member right now. They're still waiting — try again in a moment."
        }
    }

    /// Reject a pending member — turn the join request down. No crypto is involved (we're NOT handing
    /// out the group key); `remove_member` (admin-gated) drops the not-yet-active membership, so the
    /// account simply stops waiting. On success the row leaves the queue locally; fail-loud otherwise,
    /// leaving the member pending so the admin can retry.
    func reject(_ accountID: UUID) async {
        guard admitting == nil, rejecting == nil else { return }   // one action at a time
        rejecting = accountID
        defer { rejecting = nil }
        do {
            try await api.removeMember(clickID: clickID, accountID: accountID)
            if case .loaded(var rows) = state {
                rows.removeAll { $0.accountID == accountID }
                state = .loaded(rows)
            }
            resolvedNames[accountID] = nil   // drop the resolved name too; the row is gone
            Haptics.tap()
        } catch {
            admitFailure = "Couldn't turn down this request right now. They're still waiting — try again in a moment."
        }
    }
}
