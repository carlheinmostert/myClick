import Foundation

/// The narrow membership surface the member-list model depends on — exactly the three RPCs it needs
/// to list a Click's ACTIVE members and (admin-only) grant/revoke another member's admin rights — so
/// `ClickMembersModel` is unit-testable with a fake instead of a live `SupabaseClient` (mirrors
/// `MembershipAdminApi` / `OptInApprovalApi`). `ApiClient` already implements all three, so the
/// conformance adds nothing to its behaviour.
///
/// `setAdmin` is the one governance affordance wired here (grant/revoke admin). `removeMember` is
/// carried on the seam too — the model exposes it so a later refinement can offer "remove" without a
/// new seam — but the member-list UI keeps governance minimal for now (admin toggle only). Both
/// writes are admin-gated server-side; the model also gates the affordance behind the viewer's own
/// admin flag so a non-admin never sees a control the server would reject.
protocol ClickMembersApi: Sendable {
    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow]
    func setAdmin(clickID: UUID, accountID: UUID, isAdmin: Bool) async throws
    func removeMember(clickID: UUID, accountID: UUID) async throws
}

extension ApiClient: ClickMembersApi {}

/// The model behind `ClickDetailView`'s "Members" section (Clicks UX wave-2, item #4 — "once I've
/// approved somebody there's no way to see who is actually in the Click"). It lists the Click's
/// ACTIVE members (accounts) with each member's role flags, and — for an admin viewer — lets them
/// grant or revoke another member's admin rights.
///
/// **Members are ACCOUNTS, not recognised people.** This section is deliberately distinct from the
/// "Recognised people" section (item #6): a member is a human with an account and a relationship to
/// the Click (admin / capturer); a recognised person is someone opted INTO the Click's recognition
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
        let canCapture: Bool
        /// The decrypted member name, or `nil` (fail-closed) — the view shows the id-stub placeholder.
        let name: String?
        /// True for the viewer's OWN row — the UI labels it "(you)" and never offers the viewer a
        /// control to revoke their own admin (avoids locking yourself out of a Click you administer).
        let isSelf: Bool

        var id: UUID { accountID }

        /// The name to display: the decrypted name, or a neutral, non-PII id-stub placeholder. NEVER a
        /// leaked plaintext or another member's name. Matches the "Member <stub>" shape the pending
        /// queue uses, so an undecryptable member reads consistently across surfaces.
        var displayName: String {
            if let name, !name.isEmpty { return name }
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

    private let clickID: UUID
    /// The viewer's own account id — drives the "(you)" marker and suppresses a self-revoke control.
    private let selfAccountID: UUID?
    /// Whether the VIEWER is an admin of this Click — gates the grant/revoke affordance (belt to the
    /// server's braces: the RPC is admin-gated, but a non-admin should never see the control at all).
    let viewerIsAdmin: Bool
    private let api: ClickMembersApi
    /// Decrypt one member's name ciphertext on-device (via the held Click group key), or `nil`
    /// (fail-closed). Default wires `CryptoCore.openMemberName`. Injectable so a test resolves a
    /// seeded name without crypto.
    private let decryptName: (ClickMemberRow) async -> String?

    init(clickID: UUID,
         selfAccountID: UUID?,
         viewerIsAdmin: Bool,
         api: ClickMembersApi = Backend.api,
         decryptName: ((ClickMemberRow) async -> String?)? = nil) {
        self.clickID = clickID
        self.selfAccountID = selfAccountID
        self.viewerIsAdmin = viewerIsAdmin
        self.api = api
        let clickIDForDecrypt = clickID
        self.decryptName = decryptName ?? { row in
            let nameBytes = row.memberNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openMemberName(nameBytes, forClick: clickIDForDecrypt)
        }
    }

    /// Load the Click's active members (member-gated server-side — a non-member gets an empty list),
    /// then decrypt each member's name on-device. Fails loud into `.failed`.
    func load() async {
        state = .loading
        do {
            let rows = try await api.listClickMembers(clickID: clickID)
            var members: [Member] = []
            for row in rows {
                let name = await decryptName(row)
                members.append(Member(accountID: row.accountID,
                                      isAdmin: row.isAdmin,
                                      canCapture: row.canCapture,
                                      name: name,
                                      isSelf: row.accountID == selfAccountID))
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
                                      name: m.name, isSelf: m.isSelf)
                state = .loaded(Self.sorted(members))
            }
            Haptics.tap()
        } catch {
            changeFailure = newValue
                ? "Couldn't make them an admin right now. Try again in a moment."
                : "Couldn't remove their admin rights right now. Try again in a moment."
        }
    }

    /// Stable display order: admins first, then capturers, then by id (so the order doesn't jitter as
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
