import Foundation

/// The narrow membership surface the member-list model depends on — exactly the three RPCs it needs
/// to list a Click's ACTIVE members and (admin-only) grant/revoke another member's admin rights — so
/// `ClickMembersModel` is unit-testable with a fake instead of a live `SupabaseClient` (mirrors
/// `MembershipAdminApi` / `OptInApprovalApi`). `ApiClient` already implements all three, so the
/// conformance adds nothing to its behaviour.
///
/// `setAdmin` is the admin grant/revoke affordance wired here. `revokeCapture` revokes the photographer
/// role; `removeMember` drops a member from the Click (flip then rotate). All three are admin-gated
/// server-side; the model also gates the affordance behind the viewer's own admin flag so a non-admin
/// never sees a control the server would reject.
protocol ClickMembersApi: Sendable {
    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow]
    func setAdmin(clickID: UUID, accountID: UUID, isAdmin: Bool) async throws
    func removeMember(clickID: UUID, accountID: UUID) async throws
    /// Set the CALLER's OWN per-Click receive scope (`set_receive_scope`, migration 0052). Caller-scoped
    /// and member-gated server-side; the RPC rejects `all` for an ordinary member of a school Click. The
    /// member-list surface uses it to change the viewer's own receive preference inline.
    func setReceiveScope(clickID: UUID, scope: ReceiveScope) async throws
    /// Set the CALLER's OWN per-Click Stream push-poke preference (`set_stream_notifications_enabled`,
    /// migration 0065). Caller-scoped and member-gated server-side; orthogonal to receive scope — gates
    /// APNs pokes only, not in-app stream delivery. The member-list surface uses it on the viewer's own row.
    func setStreamNotificationsEnabled(clickID: UUID, enabled: Bool) async throws
    /// The VIEWER asks to become a photographer in this Click (`request_capture`, migration
    /// 0058 / ADR-0025). Self-scoped + member-gated server-side; stamps the request `requested`. Does NOT
    /// flip `can_capture` — only an admin's approval does. The member-list surface offers it on the
    /// viewer's own row when they're not already a photographer.
    func requestCapture(clickID: UUID) async throws
    /// An ADMIN grants the photographer role to a member who requested it (`approve_capture`,
    /// migration 0058 / ADR-0025). Admin-gated server-side; flips `can_capture = true`. The approve queue
    /// uses it.
    func approveCapture(clickID: UUID, accountID: UUID) async throws
    /// An ADMIN turns a photographer request down (`decline_capture`, migration 0058 /
    /// ADR-0025). Admin-gated server-side; does NOT grant `can_capture`. The approve queue uses it.
    func declineCapture(clickID: UUID, accountID: UUID) async throws
    /// An ADMIN revokes an existing photographer grant (`revoke_capture`, migration 0065 /
    /// ADR-0025). Admin-gated server-side; flips `can_capture = false`. Distinct from
    /// `decline_capture` (turns down a request, never touches an existing grant).
    func revokeCapture(clickID: UUID, accountID: UUID) async throws
    /// The VIEWER withdraws their OWN photographer grant (`relinquish_capture`, migration 0083 /
    /// ADR-0025 §6). Self-scoped + member-gated server-side — deliberately NOT admin-gated: no admin
    /// approves it and no admin can block it. Flips `can_capture = false` and resets the request state to
    /// `none` so they may ask again. The Photography section's on → off edge uses it.
    func relinquishCapture(clickID: UUID) async throws
    /// The VIEWER withdraws their OWN outstanding photographer request, before an admin has acted
    /// (`cancel_capture_request`, migration 0084 / ADR-0025 §6.5). Self-scoped + member-gated server-side,
    /// deliberately NOT admin-gated. Resets the request state to `none` (never `declined` — that is an
    /// ADMIN's decision) and leaves `can_capture` UNTOUCHED, unlike `relinquishCapture`: a membership can
    /// hold a grant AND a later request at once, so clearing it would strip a real grant. The Photography
    /// section's "Cancel request" row uses it.
    func cancelCaptureRequest(clickID: UUID) async throws
    /// An ADMIN grants the photographer role to their OWN membership in ONE atomic call
    /// (`self_grant_capture`, migration 0083 / ADR-0025 §6). Admin-gated server-side and it RAISES for a
    /// non-admin. Stamps `self_granted`, never `approved`, so the audit trail distinguishes a self-grant.
    /// The Photography section's off → on edge uses it when the viewer is an admin — an admin gets no
    /// waiting state.
    func selfGrantCapture(clickID: UUID) async throws
    /// List the members with an OUTSTANDING photographer request, for the admin's approve/decline queue
    /// (`list_pending_capture_requests`, migration 0058 / ADR-0025). Admin-gated inside the query —
    /// a non-admin gets an empty list. Each row carries the member name ciphertext (decrypted on-device).
    func listPendingCaptureRequests(clickID: UUID) async throws -> [CaptureRequestRow]
}

extension ApiClient: ClickMembersApi {}

/// The crypto seam the member-list model uses to ROTATE the Click group key after a removal
/// (PROTOCOL.md §6.4, §9). Named as a one-method protocol so the model is unit-testable with a
/// double instead of a live `CryptoCore` + Secure Enclave (mirrors `GroupKeyDistributing`).
/// `CryptoCore` implements it via `rotateGroupKey(forClick:removedAccountID:)`.
///
/// Not `Sendable` for the same reason as `GroupKeyDistributing`: the production conformer
/// (`CryptoCore`) is a reference type holding mutable key handles and is intentionally not `Sendable`.
protocol GroupKeyRotating {
    /// Mint a fresh group key, wrap it for the REMAINING members only, re-wrap the roster + re-seal
    /// the names under the new version, and (server-side) revoke live invites + delete the removed
    /// member's old wraps. Call AFTER the membership state flip. Throws if the admin isn't
    /// bootstrapped, holds no group key, or a racing admin already rotated (stale version, §6.5).
    @discardableResult
    func rotateGroupKey(forClick clickID: UUID, removedAccountID: UUID?) async throws -> DistributedGroupKey
}

extension CryptoCore: GroupKeyRotating {}

/// The model behind `ClickDetailView`'s "Members" section (Clicks UX wave-2, item #4 — "once I've
/// approved somebody there's no way to see who is actually in the Click"). It lists the Click's
/// ACTIVE members (accounts) with each member's role flags, and — for an admin viewer — lets them
/// grant or revoke another member's admin rights.
///
/// **Members are ACCOUNTS, not recognised people.** This section is deliberately distinct from the
/// "Recognised people" section (item #6): a member is a human with an account and a relationship to
/// the Click (admin / photographer); a recognised person is someone opted INTO the Click's recognition
/// roster (often a child). They are different nouns and never conflated — see `ClickRecognisedPeopleModel`.
///
/// **Member names are E2EE at rest (migration 0027).** The list read returns each member's name as
/// ciphertext sealed under the Click's group key; a co-member (the viewer holds the group key) opens
/// it on-device via `decryptName`. FAIL-CLOSED (CLAUDE.md decrypt discipline): a name that can't be
/// decrypted — an unconverted legacy member with no ciphertext, a tampered ciphertext, or the viewer
/// somehow holding no key — shows the neutral "Member <id-stub>" placeholder, NEVER plaintext leakage,
/// a crash, or another member's name.
///
/// Fail-loud on the network (CLAUDE.md "no silent fallbacks"): a failed list lands in `.failed`; a
/// failed admin change surfaces a message and leaves the member's flag unchanged so the admin sees it
/// didn't take. The admin toggle is one-at-a-time (a spinner on the working row) so a double-tap can't
/// race the backend.
@MainActor
final class ClickMembersModel: ObservableObject {
    /// One member as the section renders it: the account, the role flags, and the resolved (or
    /// fail-closed placeholder) display name. A view-model row so the SwiftUI row reads a ready name
    /// rather than re-deriving it. `Identifiable` via `accountID` so it drops into a `ForEach`.
    struct Member: Identifiable, Equatable {
        let accountID: UUID
        var isAdmin: Bool
        var canCapture: Bool
        /// The decrypted member name, or `nil` (fail-closed) — the view shows the id-stub placeholder.
        let name: String?
        /// True for the viewer's OWN row — the UI labels it "(you)" and never offers the viewer a
        /// control to revoke their own admin (avoids locking yourself out of a Click you administer).
        let isSelf: Bool
        /// Where this member sits in the photographer request-and-approve cycle (migration 0058 / 0083 /
        /// ADR-0025). On the VIEWER's own row it feeds `photographyState(canCapture:requestState:)`, which
        /// drives the Photography toggle on Click detail; on ANOTHER member's row the admin queue reads it.
        /// Mutable so an optimistic local flip (request / approve / decline / relinquish / self-grant)
        /// reflects before the write confirms.
        var captureRequestState: CaptureRequestState
        /// This member's durable per-Click receive scope (`membership.receive_scope`, migration 0052):
        /// off / mine / all. On the viewer's OWN row it's editable (a segmented picker bound to
        /// `setReceiveScope`); on another member's row an admin viewer sees it read-only. Mutable so the
        /// optimistic local update flips it before the write confirms.
        var receiveScope: ReceiveScope
        /// This member's durable per-Click Stream push-poke preference (`membership.stream_notifications_enabled`,
        /// migration 0065): when false, they still receive in-app stream content per `receiveScope` but get
        /// no APNs pokes. On the viewer's OWN row it's editable (a toggle bound to
        /// `setStreamNotificationsEnabled`). Mutable so the optimistic local update flips it before the
        /// write confirms.
        var streamNotificationsEnabled: Bool

        var id: UUID { accountID }

        /// The name to display: the decrypted name, or a neutral, non-PII id-stub placeholder. NEVER a
        /// leaked plaintext or another member's name. Matches the "Member <stub>" shape the pending
        /// queue uses, so an undecryptable member reads consistently across surfaces. On the viewer's
        /// OWN row, when the server-side member name isn't sealed yet (freshly admitted — only this
        /// device can write it), fall back to the local "Your name" source so the joiner never reads
        /// their own id-stub while reconcile is in flight.
        var displayName: String {
            if let name, !name.isEmpty { return name }
            if isSelf,
               let local = AppSettings.storedDisplayName(forAccount: accountID), !local.isEmpty {
                return local
            }
            return "Member \(String(accountID.uuidString.prefix(8)))"
        }
    }

    enum State: Equatable {
        case loading
        case loaded([Member])
        case failed(String)
    }

    @Published private(set) var state: State = .loading
    /// The account whose admin flag is currently being changed (its row shows a spinner + disables its
    /// control), or `nil` when no change is in flight. One at a time keeps the UI honest.
    @Published private(set) var changing: UUID?
    /// A failed admin change fails loud here — surfaced as an alert by the view, cleared on dismiss.
    @Published var changeFailure: String?
    /// True while the viewer's OWN receive-scope write is in flight (the picker disables to avoid a race).
    /// One at a time, mirroring `changing` for the admin toggle.
    @Published private(set) var changingScope: Bool = false
    /// A failed receive-scope change fails loud here — surfaced as an alert by the view, cleared on
    /// dismiss. The optimistic local flip is reverted before this is set.
    @Published var scopeFailure: String?
    /// True while the viewer's OWN Stream push-poke write is in flight (the toggle disables to avoid a race).
    /// One at a time, mirroring `changingScope`.
    @Published private(set) var changingNotifications: Bool = false
    /// A failed Stream push-poke change fails loud here — surfaced as an alert by the view, cleared on
    /// dismiss. The optimistic local flip is reverted before this is set.
    @Published var notificationsFailure: String?
    /// The account currently being removed (its row shows a spinner + disables its control), or `nil`
    /// when no removal is in flight. One at a time keeps the flip → rotate ordering simple.
    @Published private(set) var removing: UUID?
    /// A failed removal fails loud here — surfaced as an alert by the view, cleared on dismiss. The
    /// state flip and the key rotation surface here distinctly so the admin knows which half failed.
    @Published var removeFailure: String?
    /// The account currently being re-keyed (#495), or `nil` when none is in flight. One at a time.
    @Published private(set) var reKeying: UUID?
    /// A failed re-key fails loud here — alerted by the view, cleared on dismiss.
    @Published var reKeyFailure: String?
    /// A SUCCEEDED re-key says so, because the admin cannot otherwise tell: nothing about their own
    /// screen changes, and the member they fixed is on a different phone. Silence after a governance
    /// action reads as "did that work?", so we answer it.
    @Published var reKeyDone: String?

    /// One member asking to be a photographer, as the admin approve/decline queue renders it (migration
    /// 0058 / ADR-0025): the account + their resolved (or fail-closed placeholder) name. `Identifiable`
    /// via `accountID` so it drops into a `ForEach`.
    struct CaptureRequest: Identifiable, Equatable {
        let accountID: UUID
        /// The decrypted requester name, or `nil` (fail-closed) — the row shows the id-stub placeholder.
        let name: String?
        var id: UUID { accountID }
        /// The name to display: the decrypted name, or a neutral, non-PII id-stub placeholder — matching
        /// the "Member <stub>" shape the rest of the surfaces use, so an undecryptable requester reads
        /// consistently.
        var displayName: String {
            if let name, !name.isEmpty { return name }
            return "Member \(String(accountID.uuidString.prefix(8)))"
        }
    }

    /// The admin's photographer-request queue — members who asked to be a photographer and are awaiting an
    /// admin's decision (migration 0058 / ADR-0025). Admin-only data; a non-admin viewer gets an empty
    /// list server-side, so it's harmless to load. Drives the "Wants to be a photographer" section and its
    /// attention badge.
    @Published private(set) var captureRequests: [CaptureRequest] = []
    /// A FAILED load of the photographer-request queue fails loud here (no silent fallback — house rule): an
    /// admin must never be left looking at a silently-empty queue when the load actually errored, mistaking a
    /// network/decrypt failure for "no one's asking" and so never approving a real, waiting request. The view
    /// surfaces this as an inline error row with a Retry; cleared on a successful load.
    @Published var requestsLoadFailure: String?
    /// True while ANY of the viewer's OWN photographer-role writes is in flight — asking for the role
    /// (`requestCapture`), taking that request back (`cancelCaptureRequest`), withdrawing the role
    /// (`relinquish`), or an admin self-granting it (`selfGrantCapture`). One flag for all four because
    /// they are the same control on screen (the Photography toggle and the Cancel-request row beneath it)
    /// and must be one-at-a-time: both disable while any is in flight, so a double-tap can't race the
    /// backend. Mirrors `changingScope`.
    @Published private(set) var changingPhotographerRole: Bool = false
    /// A failed photographer-role write fails loud here — surfaced as an alert by the view, cleared on
    /// dismiss. The optimistic local flip is reverted before this is set. Write it through
    /// `showRequestFailure`, never directly: it and `requestNotice` share ONE alert on screen.
    @Published var requestFailure: String?
    /// A photographer-role write that did NOT fail but did not do what the viewer asked either —
    /// they already held the role, or an admin decided while they were tapping. Distinct from
    /// `requestFailure` because the alert title matters: "Couldn't do that" over "you already have
    /// it" would be a third untruth on a surface that has had enough of them. Write it through
    /// `showRequestNotice`, never directly.
    @Published var requestNotice: String?
    /// The account whose photographer request is currently being approved/declined (its row shows a
    /// spinner + disables its buttons), or `nil` when no decision is in flight. One at a time.
    @Published private(set) var decidingRequest: UUID?

    /// True while ANY write on this model is in flight. The background poll skips a tick on this.
    ///
    /// Not politeness — correctness. `approveRequest` drops the approved row from `captureRequests`
    /// locally and THEN re-reads; a poll landing between those two reads the server before the grant is
    /// visible and re-adds the row the admin just cleared, which then vanishes again a moment later. To
    /// the admin that reads as an approval that failed and un-failed. `removeMember` (a full key
    /// rotation) and `changingPhotographerRole` (itself a `list_click_members` read) are in here for the
    /// cheaper reason: there is no sense stacking a poll on top of either.
    var isBusy: Bool {
        changing != nil || removing != nil || reKeying != nil || decidingRequest != nil
            || changingPhotographerRole || changingScope || changingNotifications
    }
    /// A failed approve/decline fails loud here — surfaced as an alert by the view, cleared on dismiss.
    @Published var decisionFailure: String?

    /// The ONE thing the Photography section has to say back after a photographer-role write.
    ///
    /// **Why this exists as a single value.** `requestFailure` and `requestNotice` used to drive two
    /// `.alert(isPresented:)` modifiers stacked on the same view. SwiftUI presents at most one of
    /// those, and the loser's binding is never touched — so the loser stayed non-nil with no
    /// dismissal path, and every later alert on that view was suppressed by a stuck flag nothing on
    /// screen could clear. Deriving one value from the two, and clearing through one entry point,
    /// makes the double-present unrepresentable rather than merely unlikely.
    enum RoleAlert: Equatable {
        /// The write did not do what the viewer asked, and that is a failure. Title: "Couldn't do that".
        case failure(String)
        /// The write found a truth instead — they already hold the role, or an admin decided mid-tap.
        /// NOT a failure, so it must not wear a failure's title.
        case notice(String)

        var title: String {
            switch self {
            case .failure: return "Couldn't do that"
            case .notice:  return "You're already a photographer here"
            }
        }

        var message: String {
            switch self {
            case .failure(let message), .notice(let message): return message
            }
        }
    }

    /// The alert the Photography section presents, or `nil` for none. Failure outranks notice, which
    /// is a tie-break that cannot fire: `showRequestFailure` / `showRequestNotice` / `clearRequestAlerts`
    /// are the only writers and each leaves at most one of the two set. The ordering is here so the
    /// derivation stays total if a future writer forgets.
    var roleAlert: RoleAlert? {
        if let requestFailure { return .failure(requestFailure) }
        if let requestNotice { return .notice(requestNotice) }
        return nil
    }

    /// Dismiss whichever role alert is showing. One entry point, so a dismissal can never leave the
    /// other flag armed — the exact failure the two stacked alerts had.
    func dismissRoleAlert() { clearRequestAlerts() }

    /// Arm the FAILURE alert, disarming any notice. Symmetric with `showRequestNotice` on purpose:
    /// clearing only one side is how a stale flag survives a later, unrelated write.
    private func showRequestFailure(_ message: String) {
        requestNotice = nil
        requestFailure = message
    }

    /// Arm the NOTICE alert, disarming any failure.
    private func showRequestNotice(_ message: String) {
        requestFailure = nil
        requestNotice = message
    }

    /// Nothing to say — used on the success edges, which must clear BOTH. Clearing only `requestFailure`
    /// (as the awaiting edge used to) left a notice from an earlier tap showing over a write that had
    /// just succeeded.
    private func clearRequestAlerts() {
        requestFailure = nil
        requestNotice = nil
    }

    private let clickID: UUID
    /// The viewer's own account id — drives the "(you)" marker and suppresses a self-revoke control.
    private let selfAccountID: UUID?
    /// Whether the VIEWER is an admin of this Click — gates the grant/revoke affordance (belt to the
    /// server's braces: the RPC is admin-gated, but a non-admin should never see the control at all).
    let viewerIsAdmin: Bool
    private let api: ClickMembersApi
    /// Rotate the Click group key after a removal (the engine of revocation, §6.4/§9). Default wires
    /// `CryptoCore`; injectable so a test drives the flip → rotate ordering with a double.
    private let rotator: GroupKeyRotating
    /// The distribute seam, reused verbatim from admission (#495 re-key). Wrapping the current group
    /// key to a member's CURRENT identity public key is the same cryptographic act whether that member
    /// is joining or has simply lost the key they were given — see `reKeyMember`.
    private let distributor: GroupKeyDistributing
    /// Decrypt one member's name ciphertext on-device (via the held Click group key), or `nil`
    /// (fail-closed). Default wires `CryptoCore.openMemberName`. Injectable so a test resolves a
    /// seeded name without crypto.
    private let decryptName: (ClickMemberRow) async -> String?
    /// Decrypt one photographer-request row's name ciphertext on-device (also sealed under the Click
    /// group key, migration 0058/0027 — the admin is a co-member), or `nil` (fail-closed). Default wires
    /// `CryptoCore.openMemberName`. Injectable so a test resolves a seeded name without crypto.
    private let decryptRequestName: (CaptureRequestRow) async -> String?

    init(clickID: UUID,
         selfAccountID: UUID?,
         viewerIsAdmin: Bool,
         api: ClickMembersApi = Backend.api,
         rotator: GroupKeyRotating = Backend.crypto,
         distributor: GroupKeyDistributing = Backend.crypto,
         decryptName: ((ClickMemberRow) async -> String?)? = nil,
         decryptRequestName: ((CaptureRequestRow) async -> String?)? = nil) {
        self.clickID = clickID
        self.selfAccountID = selfAccountID
        self.viewerIsAdmin = viewerIsAdmin
        self.api = api
        self.rotator = rotator
        self.distributor = distributor
        let clickIDForDecrypt = clickID
        self.decryptName = decryptName ?? { row in
            let nameBytes = row.memberNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openMemberName(nameBytes, forClick: clickIDForDecrypt)
        }
        self.decryptRequestName = decryptRequestName ?? { row in
            let nameBytes = row.memberNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openMemberName(nameBytes, forClick: clickIDForDecrypt)
        }
    }

    /// Load the Click's active members (member-gated server-side — a non-member gets an empty list),
    /// then decrypt each member's name on-device. Fails loud into `.failed`.
    func load() async {
        state = .loading
        // Best-effort: seal the viewer's own member name under this Click's group key before listing,
        // so a freshly-admitted member writes `member_name_ciphertext` as soon as they open Members
        // (the admin distributed the key at admit, but only this device can call `set_member_name`).
        if let selfAccountID {
            await ProfileNameModel.reconcileMemberName(forClick: clickID, accountID: selfAccountID)
        }
        do {
            let rows = try await api.listClickMembers(clickID: clickID)
            var members: [Member] = []
            for row in rows {
                let name = await decryptName(row)
                members.append(Member(accountID: row.accountID,
                                      isAdmin: row.isAdmin,
                                      canCapture: row.canCapture,
                                      name: name,
                                      isSelf: row.accountID == selfAccountID,
                                      captureRequestState: row.captureRequestState,
                                      receiveScope: row.receiveScope,
                                      streamNotificationsEnabled: row.streamNotificationsEnabled))
            }
            state = .loaded(Self.sorted(members))
        } catch {
            state = .failed("Couldn't load who's in this Click. Check your connection and try again.")
        }
    }

    /// Grant or revoke another member's admin rights (admin-gated). One at a time; fail-loud — a failed
    /// write leaves the member's flag unchanged (the row reverts) and surfaces a message. Refuses to
    /// touch the viewer's OWN admin flag (a self-revoke could lock the only admin out of their Click).
    func setAdmin(_ accountID: UUID, to newValue: Bool) async {
        guard viewerIsAdmin else { return }            // non-admins have no governance affordance
        guard accountID != selfAccountID else { return } // never revoke your own admin from here
        guard changing == nil else { return }          // one change at a time
        changing = accountID
        defer { changing = nil }
        do {
            try await api.setAdmin(clickID: clickID, accountID: accountID, isAdmin: newValue)
            // Reflect the change locally so the toggle updates immediately, keeping the sort stable.
            if case .loaded(var members) = state,
               let idx = members.firstIndex(where: { $0.accountID == accountID }) {
                let m = members[idx]
                members[idx] = Member(accountID: m.accountID, isAdmin: newValue, canCapture: m.canCapture,
                                      name: m.name, isSelf: m.isSelf,
                                      captureRequestState: m.captureRequestState, receiveScope: m.receiveScope,
                                      streamNotificationsEnabled: m.streamNotificationsEnabled)
                state = .loaded(Self.sorted(members))
            }
            Haptics.tap()
        } catch {
            changeFailure = newValue
                ? "Couldn't make them an admin right now. Try again in a moment."
                : "Couldn't remove their admin rights right now. Try again in a moment."
        }
    }

    /// Set the VIEWER's OWN receive scope (`set_receive_scope`, caller-scoped, migration 0052). Optimistic
    /// local flip + fail-loud revert, mirroring `setAdmin`'s one-at-a-time pattern: we flip the viewer's
    /// own `Member.receiveScope` immediately so the picker responds, then write; on failure we revert to
    /// the prior value and surface a message (never a silent fallback). Only the viewer's own row carries
    /// an editable picker, so this targets `selfAccountID`.
    func setReceiveScope(_ newScope: ReceiveScope) async {
        guard let selfAccountID else { return }            // no self row → nothing to set
        guard changingScope == false else { return }       // one scope change at a time
        guard case .loaded(var members) = state,
              let idx = members.firstIndex(where: { $0.accountID == selfAccountID }) else { return }
        let prior = members[idx].receiveScope
        guard newScope != prior else { return }            // no-op
        changingScope = true
        defer { changingScope = false }
        // Optimistic local flip so the segmented picker moves at once.
        members[idx].receiveScope = newScope
        state = .loaded(members)
        do {
            try await api.setReceiveScope(clickID: clickID, scope: newScope)
            Haptics.tap()
        } catch {
            // Revert the optimistic flip to the prior value and say so (the server rejected it — e.g.
            // `all` for an ordinary member of a school Click, or a transient failure).
            if case .loaded(var reverted) = state,
               let ridx = reverted.firstIndex(where: { $0.accountID == selfAccountID }) {
                reverted[ridx].receiveScope = prior
                state = .loaded(reverted)
            }
            scopeFailure = "Couldn't change that right now. Try again in a moment."
        }
    }

    /// Set the VIEWER's OWN Stream push-poke preference (`set_stream_notifications_enabled`, caller-scoped,
    /// migration 0065). Optimistic local flip + fail-loud revert, mirroring `setReceiveScope`: we flip the
    /// viewer's own `Member.streamNotificationsEnabled` immediately so the toggle responds, then write; on
    /// failure we revert to the prior value and surface a message (never a silent fallback). Only the
    /// viewer's own row carries an editable toggle, so this targets `selfAccountID`.
    func setStreamNotificationsEnabled(_ newValue: Bool) async {
        guard let selfAccountID else { return }                 // no self row → nothing to set
        guard changingNotifications == false else { return }    // one notification change at a time
        guard case .loaded(var members) = state,
              let idx = members.firstIndex(where: { $0.accountID == selfAccountID }) else { return }
        let prior = members[idx].streamNotificationsEnabled
        guard newValue != prior else { return }                  // no-op
        changingNotifications = true
        defer { changingNotifications = false }
        // Optimistic local flip so the toggle moves at once.
        members[idx].streamNotificationsEnabled = newValue
        state = .loaded(members)
        do {
            try await api.setStreamNotificationsEnabled(clickID: clickID, enabled: newValue)
            Haptics.tap()
        } catch {
            if case .loaded(var reverted) = state,
               let ridx = reverted.firstIndex(where: { $0.accountID == selfAccountID }) {
                reverted[ridx].streamNotificationsEnabled = prior
                state = .loaded(reverted)
            }
            notificationsFailure = "Couldn't change notifications right now. Try again in a moment."
        }
    }

    /// Remove a member, then ROTATE the group key — **flip the membership 'removed' first, rotate
    /// second** (PROTOCOL.md §6.4, §9), in exactly that order, the inverse of admit's "crypto first".
    /// The flip drops the target from the active member set so the rotation's re-seal read
    /// (`fetch_rotation_reseal_inputs`, scoped to active members) already excludes them; the rotation
    /// then mints v+1 wrapped for the REMAINING members only — the removed account never receives it
    /// and is locked out of all FUTURE content (forward-immediate revocation, §9.1). The server also
    /// revokes live invites and deletes the removed member's old wraps (defence in depth).
    ///
    /// **Fail-loud, both halves distinctly (CLAUDE.md "no silent fallbacks").** A failed FLIP leaves
    /// the member in place and surfaces a message — nothing rotated, the member is untouched. A flip
    /// that SUCCEEDS but whose ROTATION fails is the dangerous in-between: the member is out of the
    /// roster but still holds the live key, so revocation is INCOMPLETE — we surface that explicitly so
    /// the admin retries (the server's `needs_rotation` honesty is the durable backstop). We drop the
    /// row from the local list only when BOTH halves land. Refuses to remove the viewer's OWN row (a
    /// self-remove from the admin surface is an accident waiting to lock someone out).
    /// Re-key ONE member who can no longer open this Click (#495, ADR-0019 Option D's promised remedy).
    ///
    /// **The gap this closes.** A member's identity key is Secure-Enclave-bound and non-syncable, so it
    /// does not survive a reinstall or a new phone — the device mints a fresh one. Every
    /// `group_key_wrap` sealed to their OLD key is then unopenable, and the Click silently stops
    /// recognising anyone for them. ADR-0019 Option B self-heals this from the vault, but
    /// `distribute_group_key` is admin-gated server-side, so a member can only recover Clicks they
    /// ADMIN. For a Click they merely joined, the fail-loud banner has always told them to "re-join, or
    /// have an admin re-admit you" — and **there was no such action in the app.** The only route was
    /// remove-then-re-invite, which rotates the key and is far heavier than the situation warrants.
    ///
    /// **Why this is safe, and why it is not a rotation.** This is an ADD, exactly as admission is
    /// (§6.2): it wraps the CURRENT group key under the member's CURRENT identity public key and
    /// upserts that one wrap. No new version is minted, no roster is re-wrapped, nobody else's wrap is
    /// touched, and no history is re-keyed. Re-keying grants access to someone who already has it on
    /// paper — nobody is being cut off — so forward secrecy is not in play. Rotation stays reserved for
    /// leave/remove, where forward-only revocation is the whole point (§6.4, §9).
    ///
    /// It reuses `distributeCurrentGroupKey` verbatim rather than reimplementing the wrap, which also
    /// means it inherits that path's guards: the admin must hold a current key, and the
    /// validate-before-share check (#502/#503) proves that key actually opens this Click's content
    /// before it is handed to anybody. An admin holding a divergent key cannot propagate it here.
    ///
    /// Idempotent and safe to repeat: the upsert simply rewrites the same wrap.
    func reKeyMember(_ accountID: UUID) async {
        guard viewerIsAdmin else { return }              // re-keying is a governance act; admins only
        // Never offered for your own row. Your own device heals itself from the vault (ADR-0019
        // Option B), and if it cannot, you hold no current key to distribute — the call below would
        // throw anyway. Refusing here keeps the failure legible instead of cryptic.
        guard accountID != selfAccountID else { return }
        guard reKeying == nil else { return }            // one at a time
        do {
            try ClicksHubFreshnessGate.requireFreshForAdmin(action: "re-send a member's key")
        } catch {
            reKeyFailure = error.localizedDescription
            return
        }
        reKeying = accountID
        defer { reKeying = nil }
        do {
            try await distributor.distributeCurrentGroupKey(toNewMember: accountID, inClick: clickID)
        } catch {
            // Fail loud and plainly. The commonest real cause is the member never having published an
            // identity key from their new install — they have to open the app once before an admin can
            // key them — and that is worth saying rather than hiding behind "try again".
            reKeyFailure = "Couldn't send their key. If they've just reinstalled, ask them to open myClick once and sign in, then try again."
            return
        }
        reKeyDone = "Done. They'll see this Click's people again next time their app refreshes."
        Haptics.tap()
    }

    func removeMember(_ accountID: UUID) async {
        guard viewerIsAdmin else { return }              // non-admins have no governance affordance
        guard accountID != selfAccountID else { return } // never remove yourself from this surface
        guard removing == nil else { return }            // one removal at a time keeps the ordering simple
        do {
            try ClicksHubFreshnessGate.requireFreshForAdmin(action: "remove a member")
        } catch {
            removeFailure = error.localizedDescription
            return
        }
        removing = accountID
        defer { removing = nil }
        // 1. FLIP FIRST: drop the target from the active roster (`remove_member`). If this throws,
        //    nothing has rotated and the member is untouched — fail loud and leave the row.
        do {
            try await api.removeMember(clickID: clickID, accountID: accountID)
        } catch {
            removeFailure = "Couldn't remove this member right now. They're still in the Click — try again in a moment."
            return
        }
        // 2. ROTATE SECOND: mint v+1 for the remaining members only, re-wrap the roster, re-seal the
        //    names, and (server-side) delete the removed member's old wraps. A throw here means the
        //    member is OUT of the roster but the key has NOT yet rotated — revocation is incomplete,
        //    so we say so plainly (the server's needs-rotation stamp is the durable backstop, and a
        //    retry completes it). We do NOT drop the row in this case — the removal didn't fully take.
        do {
            try await rotator.rotateGroupKey(forClick: clickID, removedAccountID: accountID)
        } catch {
            removeFailure = "Removed them, but couldn't finish re-keying the Click. They may still see new photos until you try again."
            return
        }
        // 3. Both halves landed — drop the row locally so the section updates immediately.
        if case .loaded(var members) = state {
            members.removeAll { $0.accountID == accountID }
            state = .loaded(Self.sorted(members))
        }
        Haptics.tap()
    }

    // MARK: - Photographer role request-and-approve (migration 0058 / ADR-0025)

    /// Re-read the authoritative membership rows after one of the viewer's OWN photographer-role
    /// writes and merge them into the ALREADY-LOADED list. Returns `false` when the read failed, in
    /// which case `state` is left exactly as it was.
    ///
    /// **The reconcile-after-write is right and stays.** `request_capture` and
    /// `cancel_capture_request` are state-stamped conditional UPDATEs that return void whether or not
    /// they moved anything, so the write landing has never been evidence. What was wrong was this
    /// reconcile's COST and its BLAST RADIUS, both inherited from calling `load()`:
    ///
    ///   * `load()` sets `state = .loading`, so the Photography section dropped to a spinner on every
    ///     toggle tap — a full-screen transition to check one row;
    ///   * it re-runs `ProfileNameModel.reconcileMemberName`, a crypto write with nothing to do with
    ///     this tap;
    ///   * it decrypts EVERY member name. On an 800-member school Click that is a re-list plus N
    ///     Secure-Enclave-backed opens per tap;
    ///   * and a FAILED reload sent the whole section to `.failed`, so one dropped packet while
    ///     checking the viewer's own row blanked the members list for everybody on screen.
    ///
    /// **Why a merge and not a single-row fetch.** There is no single-membership read RPC —
    /// `list_click_members` is the only authoritative read this surface has — so "reconcile only the
    /// viewer's own row" cannot be a narrower network call. It can be a narrower DECRYPT: the flags
    /// (`is_admin`, `can_capture`, the stamp, the two preferences) arrive in plaintext and are free,
    /// and the only expensive column is the name, so we take the fresh flags for every row and reuse
    /// the name we already opened for every account we already had. The common case — nobody joined
    /// or left between the load and the tap — costs ZERO decrypts. A member who renamed themselves
    /// keeps their old name here until the next `load()`, which is exactly what arriving on this
    /// screen already does; a name is not what this reconcile is asking about.
    /// Also the PUBLIC non-destructive re-read, used by pull-to-refresh and by the return-to-foreground
    /// reload. Those want exactly what the post-write reconcile wants — current flags, no spinner, no
    /// crypto write, no blanking the list when the network hiccups — so they share one implementation
    /// rather than growing a second, subtly different one. `load()` stays the arrival path: it is the
    /// only one that should ever show "Loading…" or reconcile the viewer's own member name.
    @discardableResult
    func refresh() async -> Bool { await reconcileViewerRow() }

    private func reconcileViewerRow() async -> Bool {
        guard case .loaded(let known) = state else {
            // Nothing loaded to merge into (the write raced a reload). Fall back to the full read —
            // the expensive path is the correct one when there is no cheaper one.
            await load()
            if case .loaded = state { return true }
            return false
        }
        let rows: [ClickMemberRow]
        do {
            rows = try await api.listClickMembers(clickID: clickID)
        } catch {
            // Leave `state` untouched. The caller reverts its own optimistic flip and says plainly
            // that it could not check — losing the whole list to `.failed` would be a far bigger lie
            // than the one this reconcile exists to stop.
            return false
        }
        // `String??`: the outer optional is "did we already have this account", the inner is the
        // fail-closed "could we open their name". Both readings matter — an account we had before
        // whose name would not open must not be re-decrypted on every tap.
        var knownNames: [UUID: String?] = [:]
        for member in known { knownNames[member.accountID] = member.name }
        var members: [Member] = []
        for row in rows {
            let name: String?
            if let alreadyOpened = knownNames[row.accountID] { name = alreadyOpened }
            else { name = await decryptName(row) }
            members.append(Member(accountID: row.accountID,
                                  isAdmin: row.isAdmin,
                                  canCapture: row.canCapture,
                                  name: name,
                                  isSelf: row.accountID == selfAccountID,
                                  captureRequestState: row.captureRequestState,
                                  receiveScope: row.receiveScope,
                                  streamNotificationsEnabled: row.streamNotificationsEnabled))
        }
        state = .loaded(Self.sorted(members))
        return true
    }

    /// Put the viewer's own request stamp back to what the server last confirmed. Used when the
    /// post-write reconcile could not read the server: the optimistic flip is a claim we can no
    /// longer support, and leaving it on screen beside "we couldn't check" would have the section
    /// contradicting its own alert. (`load()` used to do this implicitly by re-reading everything;
    /// the cheap reconcile has to do it explicitly.)
    private func revertViewerCaptureRequestState(to prior: CaptureRequestState) {
        guard let selfAccountID, case .loaded(var members) = state,
              let idx = members.firstIndex(where: { $0.accountID == selfAccountID }) else { return }
        members[idx].captureRequestState = prior
        state = .loaded(members)
    }

    /// The VIEWER asks to become a photographer in this Click (`request_capture`). Self-scoped:
    /// it targets the viewer's own membership. Does NOT flip `can_capture` — only an admin's approval
    /// does — so on success we move the viewer's own row to `requested` (the "waiting for an admin" note),
    /// not to photographer. Optimistic local flip, then a **reconcile**. One at a time.
    ///
    /// **Re-reads instead of trusting the void**, for the same reason `approveRequest` does.
    /// `request_capture` is a state-stamped conditional UPDATE that moves out of `none`/`declined`
    /// only, so a stamp it cannot move out of matched zero rows and it returned void anyway — the
    /// write landing was never evidence the ask was recorded, and the screen then read "Waiting for an
    /// admin" over a request no admin had ever been told about. The server now raises on a stamp that
    /// asserts a grant; the re-read is what makes that legible and what covers the two cases a raise
    /// cannot reach — a row that moved under an already-loaded screen, and a future stamp value this
    /// build's lenient decoder maps to `.none`. A re-read alone would not be enough either: snapping
    /// the toggle back with no explanation is itself the silent degrade. Re-read **and** say what
    /// happened. The re-read is `reconcileViewerRow()`, not `load()` — see that method for why the
    /// full-screen reload was the wrong instrument for checking one row.
    func requestCapture() async {
        guard let selfAccountID else { return }                        // no self row → nothing to request
        guard changingPhotographerRole == false else { return }        // one role write at a time
        guard case .loaded(var members) = state,
              let idx = members.firstIndex(where: { $0.accountID == selfAccountID }) else { return }
        let prior = members[idx].captureRequestState
        guard members[idx].canCapture == false else { return }              // already a photographer
        guard prior != .requested else { return }                          // already asked
        changingPhotographerRole = true
        defer { changingPhotographerRole = false }
        // Optimistic local flip so the row reads "waiting for an admin" at once.
        members[idx].captureRequestState = .requested
        state = .loaded(members)
        // RECONCILE — NEVER TRUST THE VOID. request_capture is a state-stamped conditional UPDATE:
        // it declines to act on a stamp it cannot move out of and returns void either way, so the
        // call LANDING is not evidence the ask was recorded. It is now the SERVER's job to raise on
        // a granted stamp, but this reconcile is what makes any refusal legible and what covers the
        // cases a raise cannot reach — a stale row that moved under this screen, and (ApiTypes.swift,
        // `CaptureRequestState.init(from:)`) a future stamp value this build decodes leniently to
        // `.none`. Same argument, same remedy, as `approveRequest` below.
        //
        // We do NOT branch on the thrown error (house rule: no exception-driven control flow), and we
        // do not branch on WHETHER it threw either. `request_capture` raises on an out-of-date granted
        // stamp now, so a throw no longer distinguishes "the network dropped" from "this can never
        // work" — both arrive as a thrown error, and a client that keyed on the throw would tell a
        // permanently-stuck member to "try again in a moment" forever. The SETTLED STATE picks the
        // copy, so the message describes what is true rather than what we guessed from an error.
        do {
            try await api.requestCapture(clickID: clickID)
        } catch {
            // Swallowed ON PURPOSE, and this is the one place in this file where that is right: the
            // reconcile below is the verdict, and it is strictly better informed than the error is.
        }
        // The reconcile re-reads and by definition undoes the optimistic flip on every path it
        // completes, so the only revert to keep in sync with it is the one below, for the path where
        // it could not read at all.
        let reconciled = await reconcileViewerRow()
        guard reconciled, let settled = viewerMember else {
            // The re-read itself failed (or the viewer's row vanished under it), so we genuinely do
            // not know. Say that rather than guess — and put the row back to what the server last
            // confirmed, because the optimistic `.requested` is a claim nothing now supports.
            revertViewerCaptureRequestState(to: prior)
            showRequestFailure("Couldn't check whether your request went through, so we'd rather not guess. Nothing here has changed — have another look when you're back online.")
            return
        }
        switch Self.photographyState(canCapture: settled.canCapture,
                                     requestState: settled.captureRequestState) {
        case .awaiting:
            // The ask is on the server. A throw that nevertheless landed is not a failure to report.
            clearRequestAlerts()
            Haptics.tap()
        case .on:
            // They already hold the role — this screen was stale. Said out loud, because the toggle
            // is about to snap ON and a silent flip would read as "my tap granted it".
            showRequestNotice("This screen was showing stale information. You already hold the role here, so there was nothing to ask for — we've refreshed it to match.")
        case .off:
            // Two very different reasons land here, and the STAMP tells them apart. A stamp that
            // ASSERTS a grant is the one shape request_capture cannot move out of, so retrying will
            // never work and saying "try again" would be a fresh untruth; any other stamp is one the
            // server WOULD have moved, so not moving is transient.
            //
            // WHAT CAN ACTUALLY CLEAR A GRANTED STAMP, stated accurately because the copy below is
            // built on it. Migration 0099 made BOTH membership exits reset the stamp in the same
            // statement that clears the grant: `leave_click` (the member's own exit) and
            // `remove_member` (an admin's). The photographer RPCs cannot — request/cancel/approve/
            // decline/revoke/relinquish each either no-op or refuse on this pair, and
            // `self_grant_capture` is admin-gated and self-scoped. `remove_member` also clears the
            // stamp since 0099, but it is NOT an alternative route and the copy deliberately does not
            // offer it: removal lands the membership on `'removed'`, and nothing on the server moves
            // it out again (every state-writing RPC predicates on `'pending'`/`'active'`, and
            // `join_click` promotes only `'left'`). Leaving is the one recoverable exit, and it still
            // is not a two-tap fix — hence copy that names the cost rather than implying a button.
            let assertsAGrant = settled.captureRequestState == .approved
                             || settled.captureRequestState == .selfGranted
            showRequestFailure(assertsAGrant
                ? "Couldn't ask to be a photographer here. Your membership is carrying an out-of-date photographer record, and the request can't go in while it's there. Nothing has changed. Clearing it means leaving this Click and joining again — and that isn't free: you'd need a fresh invite, an admin has to let you back in, and everyone's key here changes. Talk to an admin first."
                : "Couldn't ask to be a photographer right now. Try again in a moment.")
        }
    }

    /// The VIEWER withdraws their OWN photographer grant (`relinquish_capture`, migration 0083 /
    /// ADR-0025 §6). Self-scoped: it targets the viewer's own membership, needs no admin rights, and no
    /// admin can block it — a consent its subject cannot withdraw is not a consent. On success the
    /// viewer's own row goes back to not-a-photographer with the request state reset to `.none` (NOT
    /// `.declined` — they weren't turned down, and `.none` is what lets them ask again). Optimistic local
    /// flip + fail-loud revert, mirroring `requestCapture`. One at a time.
    func relinquish() async {
        guard let selfAccountID else { return }                        // no self row → nothing to give up
        guard changingPhotographerRole == false else { return }        // one role write at a time
        guard case .loaded(var members) = state,
              let idx = members.firstIndex(where: { $0.accountID == selfAccountID }) else { return }
        guard members[idx].canCapture else { return }                  // not a photographer → nothing to do
        let priorCanCapture = members[idx].canCapture
        let priorState = members[idx].captureRequestState
        changingPhotographerRole = true
        defer { changingPhotographerRole = false }
        // Optimistic local flip so the toggle moves at once.
        members[idx].canCapture = false
        members[idx].captureRequestState = .none
        state = .loaded(Self.sorted(members))
        do {
            try await api.relinquishCapture(clickID: clickID)
            Haptics.tap()
        } catch {
            // Revert BOTH fields to what the server last confirmed and say so (never a silent fallback) —
            // leaving the toggle reading "off" after a failed write would tell the viewer they had given
            // up a biometric-processing capability they in fact still hold.
            if case .loaded(var reverted) = state,
               let ridx = reverted.firstIndex(where: { $0.accountID == selfAccountID }) {
                reverted[ridx].canCapture = priorCanCapture
                reverted[ridx].captureRequestState = priorState
                state = .loaded(Self.sorted(reverted))
            }
            showRequestFailure("Couldn't stop being a photographer right now. You still are — try again in a moment.")
        }
    }

    /// The VIEWER withdraws their OWN outstanding photographer request (`cancel_capture_request`,
    /// migration 0084 / ADR-0025 §6.5), before an admin has acted on it. Self-scoped: needs no admin
    /// rights and no admin can block it — the asking is the data-subject's own affirmative act, so they
    /// must be able to take it back while it is still merely an act of asking.
    ///
    /// Moves the viewer's own row back to `.none` (NOT `.declined` — nobody turned them down, and
    /// `.none` is what lets them ask again). Deliberately does NOT touch `canCapture`, unlike
    /// `relinquish()`: a membership can hold a genuine grant AND a later outstanding request at once
    /// (`request_capture` does not require `can_capture == false`), so clearing it here would strip a
    /// grant the member still holds. That also means the sort order cannot move — `Self.sorted` keys on
    /// `canCapture`, which is unchanged — so this is the one photographer write that does not re-sort.
    ///
    /// Optimistic local flip, then a **reconcile**, mirroring `requestCapture()`. One at a time.
    /// `cancel_capture_request` is state-stamped on `requested` and returns void when it declines, so
    /// the write landing proves nothing here either — and unlike `request_capture` this one is
    /// deliberately NOT made to raise, because every state it declines in is a state where the
    /// caller's goal (no outstanding request) is already met. The re-read is for the race an admin can
    /// win: they may approve while the member is tapping Cancel. It goes through
    /// `reconcileViewerRow()` rather than `load()`, for the reasons set out there.
    func cancelCaptureRequest() async {
        guard let selfAccountID else { return }                        // no self row → nothing to cancel
        guard changingPhotographerRole == false else { return }        // one role write at a time
        guard case .loaded(var members) = state,
              let idx = members.firstIndex(where: { $0.accountID == selfAccountID }) else { return }
        let priorState = members[idx].captureRequestState
        guard priorState == .requested else { return }                 // nothing outstanding → don't call out
        changingPhotographerRole = true
        defer { changingPhotographerRole = false }
        // Optimistic local flip so the waiting line clears at once.
        members[idx].captureRequestState = .none
        state = .loaded(members)
        var writeThrew = false
        do { try await api.cancelCaptureRequest(clickID: clickID) } catch { writeThrew = true }
        // Same reason as requestCapture: cancel_capture_request is state-stamped on 'requested' and
        // returns void when it declines, so the write landing proves nothing. Unlike request_capture
        // this one is NOT made to raise — every state it declines in is a state where the caller's
        // goal (no outstanding request) is already met, which is where the silent no-op is correct.
        // The reconcile is still needed for the race: an admin can decide while the member taps.
        // The reconcile re-reads and by definition undoes the optimistic flip on every path it
        // completes; the only revert to keep in sync with it is the one below, for the path where it
        // could not read at all.
        let reconciled = await reconcileViewerRow()
        guard reconciled else {
            revertViewerCaptureRequestState(to: priorState)
            showRequestFailure("Couldn't check whether your request was cancelled, so we'd rather not guess. It may still be waiting for an admin — have another look when you're back online.")
            return
        }
        // KEYED ON THE REQUEST STAMP, NOT ON `photographyState`. Cancelling is orthogonal to the
        // grant — `cancel_capture_request` deliberately keeps `can_capture` out of its SET list,
        // because a membership can hold a genuine grant AND a later outstanding request at once. So
        // `photographyState` is the wrong lens here: it collapses every `canCapture == true` row to
        // `.on`, which would report the grandfathered `(true, .requested)` holder's perfectly
        // successful cancel as "an admin said yes while you were cancelling" — a fresh untruth on the
        // surface this whole change exists to stop lying on. The stamp is what the caller asked to
        // change, so the stamp is what decides the copy.
        guard let settledStamp = viewerMember?.captureRequestState else {
            // The read succeeded but the viewer's row is gone — they were removed from the Click
            // mid-tap. Nothing to report about a request on a membership that no longer exists.
            showRequestFailure("Couldn't check whether your request was cancelled, so we'd rather not guess. Have another look when you're back online.")
            return
        }
        switch settledStamp {
        case .requested:
            // Still outstanding. Leaving the row reading "not waiting" after a failed write would
            // tell the viewer their request was gone when an admin can still see and approve it.
            showRequestFailure(writeThrew
                ? "Couldn't cancel your request right now. It's still waiting for an admin — try again in a moment."
                : "Couldn't cancel your request. It's still waiting for an admin — try again in a moment.")
        case .approved, .selfGranted:
            // THE RACE: an admin decided while the member was tapping Cancel. Said out loud, because
            // the toggle is about to snap ON — the opposite of what they just asked for — and a silent
            // flip would read as "my Cancel made me a photographer".
            // "switch it off above" named a control a MEMBER no longer has — their row is an action
            // row now, not a toggle. The replacement is the phrase already used in the on-state footer
            // and in the last-photographer dialog, so the three read as one voice.
            showRequestNotice("An admin said yes while you were cancelling, so you're a photographer here now. We've refreshed this screen — you can stop being a photographer whenever you like.")
        case .none, .declined:
            // The goal is met: nothing is outstanding. `.declined` counts — an admin turned it down
            // while the member was withdrawing it, and the caption underneath the toggle already says
            // exactly that, so an alert would be noise on top of an outcome they wanted anyway.
            // (`.none` here is the ENUM case: the guard above already unwrapped the optional, so
            // `Optional.none` cannot shadow it.)
            clearRequestAlerts()
            Haptics.tap()
        }
    }

    /// An ADMIN grants the photographer role to their OWN membership (`self_grant_capture`, migration
    /// 0083 / ADR-0025 §6) in ONE atomic call. An admin gets NO waiting state: the two-party rule protects
    /// a member FROM an admin, and where one principal holds both roles there is no second party to
    /// protect. Deliberately not `requestCapture()` then `approveRequest(self)` — two round-trips, not
    /// atomic, and a failure between them would strand the admin in `.requested`, seeing THEMSELVES in
    /// their own approval queue.
    ///
    /// Stamps `.selfGranted` locally to match what the server writes — never `.approved`, which would
    /// make the admin's self-grant indistinguishable from a member's request that an admin approved.
    /// Optimistic local flip + fail-loud revert. One at a time.
    func selfGrantCapture() async {
        guard viewerIsAdmin else { return }                            // the RPC raises for a non-admin
        guard let selfAccountID else { return }                        // no self row → nothing to grant
        guard changingPhotographerRole == false else { return }        // one role write at a time
        guard case .loaded(var members) = state,
              let idx = members.firstIndex(where: { $0.accountID == selfAccountID }) else { return }
        guard members[idx].canCapture == false else { return }         // already a photographer
        let priorState = members[idx].captureRequestState
        changingPhotographerRole = true
        defer { changingPhotographerRole = false }
        // Optimistic local flip so the toggle moves at once.
        members[idx].canCapture = true
        members[idx].captureRequestState = .selfGranted
        state = .loaded(Self.sorted(members))
        do {
            try await api.selfGrantCapture(clickID: clickID)
            Haptics.tap()
        } catch {
            if case .loaded(var reverted) = state,
               let ridx = reverted.firstIndex(where: { $0.accountID == selfAccountID }) {
                reverted[ridx].canCapture = false
                reverted[ridx].captureRequestState = priorState
                state = .loaded(Self.sorted(reverted))
            }
            showRequestFailure("Couldn't make you a photographer right now. Try again in a moment.")
        }
    }

    /// The three states the Photography toggle renders (ADR-0025 §6 / migration 0083). Lives on the model
    /// rather than inside the view so the derivation below is directly testable — the reachability of the
    /// `off` fall-through is the whole point of it.
    enum PhotographyState: Equatable {
        /// The role is held. Toggle on, enabled.
        case on
        /// Asked, waiting on an admin. Toggle **off** and disabled — rendering it *on* would claim a
        /// grant that does not exist, and this surface reads fail-closed: it shows what you may DO, never
        /// what you have ASKED to do.
        case awaiting
        /// Not a photographer and not waiting. Toggle off, enabled.
        case off
    }

    /// Derive the toggle state from the two authoritative fields. **Total by construction**: `off` is the
    /// fall-through, deliberately NOT an enumeration of `{none, declined}`.
    ///
    /// That matters because `!canCapture && state == .approved` WAS reachable in real data, and the
    /// total derivation is what stopped it rendering nothing. Until migration 0099, `leave_click` and
    /// `remove_member` cleared `can_capture` **without** resetting `capture_request_state`, so a member
    /// who left or was removed and later rejoined carried `approved` with no grant. 0099 closed that at
    /// the source — both exit RPCs now reset the stamp in the same statement — and backfilled the rows
    /// already written, so the combination is no longer MINTABLE.
    ///
    /// The fall-through nevertheless stays total, for two reasons that outlive the fix. First, a row can
    /// still legitimately sit at `!canCapture` with a stamp that is neither `.requested` nor `.none`:
    /// `.declined` is the ordinary case, and 0099's own NOT-SWEPT block records that a `.declined` stamp
    /// carried through an exit before the fix is deliberately left standing rather than erased, because
    /// it is a real admin decision. Second, an enumeration would leave any future sixth value unmapped
    /// and the section would render nothing — a member who simply cannot find the control, with no error
    /// to explain why. `off` is the fail-closed reading for both.
    ///
    /// **Rendering it `off` was never the whole answer, and no fourth case is the fix.** `off` leaves the
    /// toggle enabled, and the write it routes to (`request_capture`) is a state-stamped conditional
    /// UPDATE that can refuse SILENTLY — so the member tapped, the call landed, and the screen claimed a
    /// request that was never recorded. A `.wedged` case would render a shape the schema can no longer
    /// mint AND still miss the two instances that survive 0099: a row that moved to `(true, .approved)`
    /// under an already-loaded screen derives to a perfectly legitimate `off`, and an unrecognised future
    /// stamp decodes to `.none` and derives to `off` too. The mechanism that catches all three lives in
    /// `requestCapture()`: re-read after the write and say what actually happened. This derivation stays
    /// exactly as total, and exactly as small, as it is.
    static func photographyState(canCapture: Bool,
                                 requestState: CaptureRequestState) -> PhotographyState {
        if canCapture { return .on }
        if requestState == .requested { return .awaiting }
        return .off
    }

    /// True when the viewer is this Click's ONLY photographer — drives the warning shown before they
    /// switch themselves off (ADR-0025 §6.4): withdrawing leaves nobody able to take photos under the
    /// Click. It is a WARNING and never a block; blocking would make the exit conditional on someone
    /// else's presence, which is exactly what the consent-withdrawal rule forbids.
    ///
    /// `false` before the list loads (we don't warn on a guess) and `false` for a viewer who isn't a
    /// photographer. Counts across the loaded ACTIVE members, which is what `list_click_members` returns.
    var viewerIsOnlyPhotographer: Bool {
        guard let selfAccountID, case .loaded(let members) = state else { return false }
        let photographers = members.filter(\.canCapture)
        return photographers.count == 1 && photographers.first?.accountID == selfAccountID
    }

    /// Load the Click's photographer-request queue (admin-gated server-side — a non-admin gets an empty
    /// list), then decrypt each requester's name on-device so the admin sees WHO is asking.
    ///
    /// FAIL LOUD (house rule — no silent fallbacks): a failed load surfaces `requestsLoadFailure` (the view
    /// shows an inline error row + Retry) instead of quietly emptying the queue. Silently emptying it would
    /// make a network/decrypt failure indistinguishable from "no one's asking", so an admin could leave a real
    /// photographer request waiting forever, never knowing it existed. A SUCCESSFUL load clears the failure.
    func loadCaptureRequests() async {
        do {
            let rows = try await api.listPendingCaptureRequests(clickID: clickID)
            var requests: [CaptureRequest] = []
            for row in rows {
                let name = await decryptRequestName(row)
                requests.append(CaptureRequest(accountID: row.accountID, name: name))
            }
            // CHANGE-GUARDED because this now runs on a timer while an admin sits on the screen. An
            // unconditional assignment publishes `objectWillChange` every tick and re-evaluates the whole
            // subscreen body — including its frosted backdrop — for a queue that is almost always
            // identical to the one already on screen. `CaptureRequest` is `Equatable` precisely so this
            // comparison is cheap.
            if captureRequests != requests { captureRequests = requests }
            requestsLoadFailure = nil
        } catch {
            // Do NOT discard a last-known-good queue on a transient failure — leave whatever loaded before in
            // place and say plainly that the refresh failed, so the admin both keeps what we knew AND learns
            // the latest fetch didn't land.
            requestsLoadFailure = "Couldn't load who's asking to be a photographer. Tap to try again."
        }
    }

    /// How many members are waiting to be approved as photographers — drives the section's attention
    /// badge. `0` for a non-admin (the queue loads empty).
    var captureRequestCount: Int { captureRequests.count }

    /// An ADMIN approves a member's photographer request (`approve_capture`): flips their
    /// `can_capture` on and drops them from the queue. One at a time; fail-loud — a failed approve leaves
    /// the request in the queue and surfaces a message.
    ///
    /// **Reloads instead of flipping blind.** `approve_capture` grants only on an OUTSTANDING request
    /// (its predicate requires `capture_request_state = 'requested'`), so against a request the member has
    /// since cancelled (`cancel_capture_request`, migration 0084) it correctly matches zero rows, grants
    /// nothing, and notifies nobody — but it returns void and does NOT error. An unconditional optimistic
    /// flip therefore marked the member a granted **Photographer** on the admin's screen when the server
    /// had granted nothing, misreporting a biometric-processing capability until the next load. Cancelling
    /// is what makes that reachable, so we re-read the authoritative rows rather than trusting the write.
    func approveRequest(_ accountID: UUID) async {
        guard viewerIsAdmin else { return }                // non-admins have no governance affordance
        guard decidingRequest == nil else { return }       // one decision at a time
        do {
            try ClicksHubFreshnessGate.requireFreshForAdmin(action: "approve a photographer request")
        } catch {
            decisionFailure = error.localizedDescription
            return
        }
        decidingRequest = accountID
        defer { decidingRequest = nil }
        do {
            try await api.approveCapture(clickID: clickID, accountID: accountID)
            captureRequests.removeAll { $0.accountID == accountID }
            // Re-read rather than flip blind: a since-cancelled request is a silent no-op server-side, so
            // the write landing does NOT mean a grant was made. The reload is what keeps the
            // "Photographer" tag honest — it shows what the server actually holds.
            await load()
            Haptics.tap()
        } catch {
            decisionFailure = "Couldn't make them a photographer right now. Their request is still waiting — try again in a moment."
        }
    }

    /// An ADMIN revokes another member's existing photographer grant (`revoke_capture`, migration
    /// 0065). One at a time; fail-loud — a failed revoke leaves the flag unchanged and surfaces a
    /// message. Refuses to touch the viewer's OWN row — the viewer's own withdrawal is `relinquish()`,
    /// a self-scoped act that needs no admin rights and lives on the Photography section.
    func revokeCapture(_ accountID: UUID) async {
        guard viewerIsAdmin else { return }
        guard accountID != selfAccountID else { return }
        guard changing == nil else { return }
        do {
            try ClicksHubFreshnessGate.requireFreshForAdmin(action: "revoke photographer access")
        } catch {
            changeFailure = error.localizedDescription
            return
        }
        changing = accountID
        defer { changing = nil }
        do {
            try await api.revokeCapture(clickID: clickID, accountID: accountID)
            if case .loaded(var members) = state,
               let idx = members.firstIndex(where: { $0.accountID == accountID }) {
                members[idx].canCapture = false
                members[idx].captureRequestState = .none
                state = .loaded(Self.sorted(members))
            }
            Haptics.tap()
        } catch {
            changeFailure = "Couldn't remove their photographer role right now. Try again in a moment."
        }
    }

    /// An ADMIN turns a member's photographer request down (`decline_capture`): drops them from
    /// the queue WITHOUT granting `can_capture`. One at a time; fail-loud. The member may ask again later.
    func declineRequest(_ accountID: UUID) async {
        guard viewerIsAdmin else { return }                // non-admins have no governance affordance
        guard decidingRequest == nil else { return }       // one decision at a time
        decidingRequest = accountID
        defer { decidingRequest = nil }
        do {
            try await api.declineCapture(clickID: clickID, accountID: accountID)
            captureRequests.removeAll { $0.accountID == accountID }
            // Reflect the decline in the active-members list (the row's own "waiting" note clears).
            if case .loaded(var members) = state,
               let idx = members.firstIndex(where: { $0.accountID == accountID }) {
                members[idx].captureRequestState = .declined
                state = .loaded(members)
            }
            Haptics.tap()
        } catch {
            decisionFailure = "Couldn't turn down this request right now. It's still waiting — try again in a moment."
        }
    }

    /// The viewer's own membership row once the list has loaded, or `nil` before load / when unsigned-in.
    var viewerMember: Member? {
        guard let selfAccountID,
              case .loaded(let members) = state else { return nil }
        return members.first { $0.accountID == selfAccountID }
    }

    /// A receive scope as a short read-only label (admin view of another member's row).
    static func receiveScopeLabel(_ scope: ReceiveScope) -> String {
        switch scope {
        case .off:  return "Off"
        case .mine: return "My family"
        case .all:  return "Everything"
        }
    }

    /// Stable display order: admins first, then photographers, then by id (so the order doesn't jitter as
    /// flags change). Names aren't a sort key — they can be fail-closed placeholders, and a sort by a
    /// partially-decrypted set would reorder unpredictably between viewers.
    private static func sorted(_ members: [Member]) -> [Member] {
        members.sorted { a, b in
            if a.isAdmin != b.isAdmin { return a.isAdmin && !b.isAdmin }
            if a.canCapture != b.canCapture { return a.canCapture && !b.canCapture }
            return a.accountID.uuidString < b.accountID.uuidString
        }
    }
}
