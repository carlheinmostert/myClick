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
    /// A failed admit fails loud here — surfaced as an alert by the view, cleared on dismiss.
    @Published var admitFailure: String?

    private let clickID: UUID
    private let api: MembershipAdminApi
    private let distributor: GroupKeyDistributing

    init(clickID: UUID,
         api: MembershipAdminApi = Backend.api,
         distributor: GroupKeyDistributing = Backend.crypto) {
        self.clickID = clickID
        self.api = api
        self.distributor = distributor
    }

    /// Load the Click's pending-members queue (admin-gated server-side — a non-admin gets an
    /// empty list, which renders as "no one waiting"). Fails loud into `.failed`.
    func load() async {
        state = .loading
        do {
            state = .loaded(try await api.listPendingMembers(clickID: clickID))
        } catch {
            state = .failed("Couldn't load who's waiting to join. Check your connection and try again.")
        }
    }

    /// Admit a pending member — **distribute the group key, then flip the membership active**
    /// (PROTOCOL.md §6.2), in exactly that order. The distribution gives the new member the
    /// Click's current group key; only on its success do we call `admit_member`. If the
    /// distribution throws, we ABORT — `admit_member` is never reached, so the member stays
    /// pending rather than being activated without a key (fail-closed on the crypto step). On
    /// full success the row is dropped from the list locally and a fresh reload is left to the
    /// caller's `onChange` if it wants the authoritative count.
    func admit(_ accountID: UUID) async {
        guard admitting == nil else { return }   // one admit at a time
        admitting = accountID
        defer { admitting = nil }
        do {
            // 1. CRYPTO FIRST: hand the new member the current group key (§6.2). A throw here
            //    aborts before any state flip — we must never admit a keyless member.
            try await distributor.distributeCurrentGroupKey(toNewMember: accountID, inClick: clickID)
            // 2. ONLY THEN flip the membership pending → active.
            try await api.admitMember(clickID: clickID, accountID: accountID)
            // Drop the admitted member from the local queue so the section updates immediately.
            if case .loaded(var rows) = state {
                rows.removeAll { $0.accountID == accountID }
                state = .loaded(rows)
            }
            Haptics.tap()
        } catch {
            // Fail loud, leave the member in the pending list (the admit did NOT take). The
            // distribute-failed and admit-failed cases land here identically: in both, the
            // member is still pending, so the admin can retry.
            admitFailure = "Couldn't admit this member right now. They're still waiting — try again in a moment."
        }
    }
}
