import Foundation

/// The narrow surface the recognised-people model depends on — the RPC to list a Click's APPROVED
/// opted-in persons (migration 0028) and the existing guardian-gated `opt_out_person` revoke (the
/// swipe-to-remove action) — so `ClickRecognisedPeopleModel` is unit-testable with a fake instead of a
/// live `SupabaseClient` (mirrors `OptInApprovalApi`). `ApiClient` already implements both, so the
/// conformance adds nothing to their behaviour.
protocol RecognisedPeopleApi: Sendable {
    func listClickRecognisedPeople(clickID: UUID) async throws -> [RecognisedPersonRow]
    /// A guardian opts a person back out of THIS Click (revokes recognition consent). Guardian-gated
    /// server-side — a non-guardian's call fails, which the model surfaces fail-loud (the person stays).
    func optOutPerson(clickID: UUID, personID: UUID) async throws
    /// A guardian sets whether one recognised child appears in shared (published) copies for THIS Click
    /// (`set_distribution`, migration 0052). Guardian-gated server-side — a non-guardian's call fails,
    /// which the model surfaces fail-loud and reverts the optimistic row.
    func setDistribution(clickID: UUID, personID: UUID, distribute: Bool) async throws
}

extension ApiClient: RecognisedPeopleApi {}

/// The model behind `ClickDetailView`'s "Recognised people" section (Clicks UX wave-2 #6 — "there's a
/// CHILD or somebody whose biometrics you control, not a member"). It lists the PERSONS opted into the
/// Click's recognition roster — the people a member's camera will recognise here.
///
/// **A recognised person is NOT a member.** A member is an ACCOUNT with a relationship to the Click
/// (admin / capturer); a recognised person is someone opted INTO the Click (often a child). This
/// section is the deliberate counterpart to `ClickMembersModel` so the two nouns are never conflated.
///
/// **Names are E2EE at rest (migration 0020/0028).** The list read returns each person's name as
/// ciphertext (sealed under the person's content key) PLUS the `.group` content-key wrap + its version
/// the viewer uses to recover the content key (the viewer is a Click member, so holds the group key)
/// and decrypt the name on-device. After the load, `resolveNames()` decrypts each person's name; the
/// row reads it via `displayName(forPerson:)`. FAIL-CLOSED (CLAUDE.md decrypt discipline): a name that
/// can't be decrypted shows a neutral placeholder, NEVER plaintext leakage, a crash, or another
/// person's name. Exactly the audience entitled to recognise the person (every Click member) can read
/// the name; the server, neither.
///
/// Fail-loud on the network (CLAUDE.md "no silent fallbacks"): a failed list lands in `.failed`.
@MainActor
final class ClickRecognisedPeopleModel: ObservableObject {
    enum State: Equatable {
        case loading
        case loaded([RecognisedPersonRow])
        case failed(String)
    }

    @Published private(set) var state: State = .loading
    /// Decrypted person names per person id, filled by `resolveNames()` after a load. A person absent
    /// here has no resolvable name (fail-closed); the row shows a neutral placeholder.
    @Published private(set) var resolvedNames: [UUID: String] = [:]
    /// The person currently being removed from recognition (its row shows a spinner), or `nil` when none
    /// is in flight. One at a time keeps the UI honest.
    @Published private(set) var removing: UUID?
    /// A failed remove fails loud here — surfaced as an alert by the view, cleared on dismiss. A
    /// non-guardian's revoke is rejected server-side and lands here (the person stays in the list).
    @Published var removeFailure: String?
    /// A failed distribute toggle fails loud here — surfaced as an alert by the view, cleared on dismiss.
    /// A non-guardian's call is rejected server-side and lands here; the optimistic row is reverted so the
    /// shown state never diverges from the server (an over-claimed "shared" must be impossible).
    @Published var distributeFailure: String?
    /// The person ids the CURRENT account guards (`fetch_my_persons`, guardianship-gated server-side),
    /// loaded alongside the roster. The row uses this to decide GUARDIAN (editable distribute toggle) vs
    /// read-only — a SERVER-truth signal that SURVIVES A REINSTALL, unlike the local roster (which a
    /// reinstall wipes, leaving a guardian unable to edit their own child's sharing). Empty on a fetch
    /// failure → the row falls back to the local-roster check. The server re-checks `is_guardian` on
    /// every write regardless, so this only gates which control SHOWS — never trusted as authorization.
    @Published private(set) var guardedPersonIDs: Set<UUID> = []

    private let clickID: UUID
    private let api: RecognisedPeopleApi
    /// Decrypt one person's name ciphertext on-device (via the Click group key → content key), or `nil`
    /// (fail-closed). Default wires `CryptoCore.openRecognisedPersonName`. Injectable for tests.
    private let decryptName: (RecognisedPersonRow) async -> String?
    /// The current account's guarded person ids (server-truth). Default reads `fetch_my_persons`; fail-
    /// soft — an empty set on error, so the row falls back to the local-roster guardian check.
    private let myGuardedPersonIDs: () async -> Set<UUID>

    init(clickID: UUID,
         api: RecognisedPeopleApi = Backend.api,
         decryptName: ((RecognisedPersonRow) async -> String?)? = nil,
         myGuardedPersonIDs: (() async -> Set<UUID>)? = nil) {
        self.clickID = clickID
        self.api = api
        self.myGuardedPersonIDs = myGuardedPersonIDs ?? {
            Set(((try? await Backend.api.fetchMyPersons()) ?? []).map(\.personID))
        }
        let clickIDForDecrypt = clickID
        self.decryptName = decryptName ?? { row in
            let nameBytes = row.displayNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            let wrapBytes = row.wrappedContentKeyBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openRecognisedPersonName(
                nameCiphertext: nameBytes,
                wrappedContentKey: wrapBytes,
                groupKeyVersionID: row.groupKeyVersionID,
                inClick: clickIDForDecrypt)
        }
    }

    /// Load the Click's approved recognised people (member-gated server-side — a non-member gets an
    /// empty list), then decrypt each person's name on-device. Fails loud into `.failed`.
    func load() async {
        state = .loading
        // Server-truth guardian set first (fail-soft — an error leaves it empty and the row falls back to
        // the local-roster check). Loaded before the list so the rows render with the right control.
        guardedPersonIDs = await myGuardedPersonIDs()
        do {
            let rows = try await api.listClickRecognisedPeople(clickID: clickID)
            await resolveNames(rows)
            state = .loaded(rows)
        } catch {
            state = .failed("Couldn't load who's recognised here. Check your connection and try again.")
        }
    }

    /// Decrypt every recognised person's name on-device (via the Click group key → content key). Fail-
    /// closed: a name that can't be opened is absent from the map and the row shows a neutral placeholder
    /// (never a leaked stub or another person's name).
    private func resolveNames(_ rows: [RecognisedPersonRow]) async {
        var resolved: [UUID: String] = [:]
        for row in rows {
            if let name = await decryptName(row) { resolved[row.personID] = name }
        }
        resolvedNames = resolved
    }

    /// The decrypted name for a person, or `nil` (fail-closed). The row reads this; an absent name shows
    /// a neutral placeholder rather than the server's non-PII stub or another person's name.
    func displayName(forPerson personID: UUID) -> String? {
        resolvedNames[personID]
    }

    /// The number of recognised people, or `0` while loading / failed — the call-site row's `[count]`.
    var count: Int {
        if case .loaded(let rows) = state { return rows.count }
        return 0
    }

    /// Remove a person from THIS Click's recognition — the existing guardian-gated `opt_out_person`
    /// revoke (the swipe-to-remove action). One at a time; fail-loud — a failed revoke (including a
    /// non-guardian's, which the server rejects) leaves the person in the list and surfaces a message.
    /// On success the row drops locally so the list updates immediately. The guardian's other Clicks and
    /// their family-Click recognition are untouched — this opts the person out of just this one Click.
    func revoke(_ personID: UUID) async {
        guard removing == nil else { return }   // one at a time
        removing = personID
        defer { removing = nil }
        do {
            try await api.optOutPerson(clickID: clickID, personID: personID)
            if case .loaded(var rows) = state {
                rows.removeAll { $0.personID == personID }
                state = .loaded(rows)
            }
            resolvedNames[personID] = nil   // drop the resolved name too; the row is gone
            Haptics.tap()
        } catch {
            removeFailure = "Couldn't remove this person from recognition right now. They're still recognised here — try again in a moment."
        }
    }

    /// Set whether one recognised child APPEARS in shared (published) copies for THIS Click (the per-child
    /// "Appear in shared photos" toggle, `set_distribution`). Guardian-gated server-side. OPTIMISTIC: flip the
    /// local row immediately (the Toggle reflects the intent at once), then call the RPC; on FAILURE revert to
    /// the prior value and surface `distributeFailure` fail-loud (a non-guardian's call is rejected server-
    /// side and lands here). Reverting on failure is the fail-closed discipline for the UI: the shown state
    /// must never over-claim "shared" beyond what the server actually holds. Distribution-OFF takes effect on
    /// the next published copy (the seal path reads it fresh + fail-closed); it does not reach photos already
    /// shared (revocation is forward-only), and never touches the child's recognition or My Photos clarity.
    func setDistribution(_ personID: UUID, to distribute: Bool) async {
        guard case .loaded(var rows) = state,
              let index = rows.firstIndex(where: { $0.personID == personID }) else { return }
        let previous = rows[index].distribute
        guard previous != distribute else { return }   // no-op: already in the requested state
        // Optimistic local flip — replace the row in place (RecognisedPersonRow is a value type).
        rows[index].distribute = distribute
        state = .loaded(rows)
        do {
            try await api.setDistribution(clickID: clickID, personID: personID, distribute: distribute)
            Haptics.tap()
        } catch {
            // Revert the optimistic flip to the prior value — the server rejected it (e.g. a non-guardian),
            // so the shown state must fall back to what's actually held, never an over-claimed "shared".
            if case .loaded(var current) = state,
               let i = current.firstIndex(where: { $0.personID == personID }) {
                current[i].distribute = previous
                state = .loaded(current)
            }
            distributeFailure = distribute
                ? "Couldn't turn sharing on for this child right now. Their setting is unchanged — try again in a moment."
                : "Couldn't turn sharing off for this child right now. Their setting is unchanged — try again in a moment."
        }
    }
}
