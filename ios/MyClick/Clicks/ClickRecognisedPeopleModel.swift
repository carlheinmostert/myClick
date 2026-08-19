import Foundation
import RecognitionKit

/// The narrow surface the recognised-people model depends on — the RPC to list a Click's recognised
/// (opted-in, state='approved') persons (migration 0028), the guardian-gated `opt_out_person` revoke
/// (switch-1 OFF: a guardian removes their OWN child), the guardian-gated `set_distribution` share
/// toggle (switch 2, migration 0052), the guardian-gated `withdraw_distribution` STOP (migration 0045 —
/// onward delivery of what this Click already published), and the admin-gated `admin_remove_person`
/// (migration 0053 — the admin removes ANOTHER guardian's recognised child from the roster). So
/// `ClickRecognisedPeopleModel` is unit-testable with a fake instead of a live `SupabaseClient`.
/// `ApiClient` already implements all five, so the conformance adds nothing to their behaviour.
protocol RecognisedPeopleApi: Sendable {
    func listClickRecognisedPeople(clickID: UUID) async throws -> [RecognisedPersonRow]
    /// A guardian opts a person back out of THIS Click (revokes recognition consent) — switch-1 OFF for
    /// one of the guardian's OWN children. Guardian-gated server-side; a non-guardian's call fails, which
    /// the model surfaces fail-loud (the person stays).
    func optOutPerson(clickID: UUID, personID: UUID) async throws
    /// A guardian sets whether one recognised child appears in shared (published) copies for THIS Click
    /// (`set_distribution`, migration 0052) — switch 2. Guardian-gated server-side; a non-guardian's call
    /// fails, which the model surfaces fail-loud and reverts the optimistic row.
    ///
    /// FORWARD-ONLY by explicit design: it never touches the distribution-revoked marker, so it cannot
    /// stop a copy this Click has already published. That job is `withdrawDistribution`.
    func setDistribution(clickID: UUID, personID: UUID, distribute: Bool) async throws
    /// A guardian STOPS ONWARD DELIVERY of the photos of one dependent this Click has ALREADY published
    /// (`withdraw_distribution`, migration 0045). Guardian-gated server-side; a non-guardian's call fails,
    /// which the model surfaces fail-loud (nothing changed). A DIFFERENT act from `setDistribution` — it
    /// reaches backward, it is immediate and pending on nobody, and it denies the blobs rather than
    /// destroying them (they expire on their own clock).
    func withdrawDistribution(clickID: UUID, personID: UUID) async throws
    /// An ADMIN removes a recognised person from THIS Click's roster (`admin_remove_person`, migration
    /// 0053) — the admin's curation lever over OTHER guardians' children. Admin-gated server-side; a
    /// non-admin's call fails, which the model surfaces fail-loud (the person stays).
    func adminRemovePerson(clickID: UUID, personID: UUID) async throws
}

extension ApiClient: RecognisedPeopleApi {}

/// The model behind the **two-toggle Recognised-people screen** (`ClickRecognisedPeopleSection`) for a
/// NON-FAMILY Click. It composes the caller's OWN guarded people against this Click's recognition roster
/// so each of the guardian's children renders as a card with two switches:
///
///   * **Switch 1 — Recognise [child] in/at [Click]** = the opt-in association. ON (from off) runs the
///     EXISTING cross-Click opt-in flow (`OptInChildModel`, presented as a sheet, so the consent gate +
///     crypto are reused verbatim, never duplicated); under migration 0053 the opt-in lands as APPROVED
///     immediately (no pending, no admin pre-approval). OFF (from on) calls `opt_out_person` (`revoke`) —
///     the guardian removes their own child.
///   * **Switch 2 — Appear in the streamed photos** = `set_distribution` (`setDistribution`). Enabled
///     only when switch 1 is ON; defaults OFF when newly recognised (fail-closed).
///
/// For an ADMIN viewer, the screen also lists the recognised people the admin does NOT guard — the
/// "Others recognised here" curation section — each removable via `adminRemovePerson`.
///
/// **A recognised person is NOT a member.** A member is an ACCOUNT with a relationship to the Click
/// (admin / photographer); a recognised person is someone opted INTO the Click (often a child). This is the
/// deliberate counterpart to `ClickMembersModel` so the two nouns are never conflated.
///
/// **Names are E2EE at rest (migration 0020/0028).** The roster read returns each person's name as
/// ciphertext (sealed under the person's content key) PLUS the `.group` content-key wrap + version the
/// viewer (a Click member, holding the group key) recovers the content key with and decrypts the name on-
/// device. FAIL-CLOSED (CLAUDE.md decrypt discipline): a name that can't be decrypted shows a neutral
/// placeholder, NEVER plaintext leakage, a crash, or another person's name.
///
/// **The recognition gate is unchanged.** A person is recognised iff `list_click_recognised_people`
/// returns them — i.e. their opt-in is APPROVED. Switch-1-ON's job ends when `opt_in_person` (now
/// immediate-approved) returns; switch-1 state is then read back from that same approved-roster read.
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
    /// is in flight. One at a time keeps the UI honest. Covers BOTH the guardian's own-child opt-out and
    /// the admin's removal of another's child.
    @Published private(set) var removing: UUID?
    /// A failed remove fails loud here — surfaced as an alert by the view, cleared on dismiss. A
    /// non-guardian's revoke (or a non-admin's admin-remove) is rejected server-side and lands here (the
    /// person stays in the list).
    @Published var removeFailure: String?
    /// A failed distribute toggle fails loud here — surfaced as an alert by the view, cleared on dismiss.
    /// A non-guardian's call is rejected server-side and lands here; the optimistic row is reverted so the
    /// shown state never diverges from the server (an over-claimed "shared" must be impossible).
    @Published var distributeFailure: String?
    /// The person whose already-published photos are being stopped (`withdraw_distribution` in flight), or
    /// `nil` when none is. One at a time, like the removes.
    @Published private(set) var withdrawing: UUID?
    /// A failed withdrawal fails loud here — surfaced as an alert by the view, cleared on dismiss. There is
    /// NOTHING optimistic about this one: the local row is only touched once the server has committed, so a
    /// failure means the photos really are still being handed out and the message has to say so.
    @Published var withdrawFailure: String?
    /// The people this SESSION has successfully withdrawn — purely so the view can confirm what just
    /// happened and stop offering a control with nothing left to do.
    ///
    /// **This is session state, not server truth, and must never be read as "has never been withdrawn".**
    /// No RPC exposes `distribution_revocation`, so a fresh `load()` legitimately comes back empty even for
    /// a dependent withdrawn yesterday. The view treats an absent id as "we don't know" and simply offers
    /// the control — re-running it is harmless, the marker being `greatest(old, new)` — never as a claim
    /// that photos are still going out.
    @Published private(set) var withdrawn: Set<UUID> = []
    /// The person ids the CURRENT account guards (`fetch_my_persons`, guardianship-gated server-side),
    /// loaded alongside the roster. This is the SERVER-truth signal — it SURVIVES A REINSTALL, unlike the
    /// local roster — used to scope which people are the guardian's own (their two-toggle cards) vs the
    /// admin's "Others recognised here" section. Empty on a fetch failure. The server re-checks
    /// `is_guardian` / `is_admin` on every write regardless, so this only gates which control SHOWS.
    @Published private(set) var guardedPersonIDs: Set<UUID> = []

    private let clickID: UUID
    private let api: RecognisedPeopleApi
    /// Decrypt one person's name ciphertext on-device (via the Click group key → content key), or `nil`
    /// (fail-closed). Default wires `CryptoCore.openRecognisedPersonName`. Injectable for tests.
    private let decryptName: (RecognisedPersonRow) async -> String?
    /// The current account's guarded person ids (server-truth). Default reads `fetch_my_persons`; fail-
    /// soft — an empty set on error.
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

    /// Load the Click's approved recognised people (member-gated server-side — a non-member gets an empty
    /// list), then decrypt each person's name on-device. Fails loud into `.failed`.
    func load() async {
        state = .loading
        // Server-truth guardian set first (fail-soft — an error leaves it empty). Loaded before the list so
        // the per-child scoping (own children vs the admin "Others" section) is right on first render.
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

    /// The decrypted name for a person, or `nil` (fail-closed). An absent name shows a neutral placeholder
    /// rather than the server's non-PII stub or another person's name.
    func displayName(forPerson personID: UUID) -> String? {
        resolvedNames[personID]
    }

    /// The number of recognised people, or `0` while loading / failed — the call-site row's `[count]`.
    var count: Int {
        if case .loaded(let rows) = state { return rows.count }
        return 0
    }

    // MARK: - Composed per-child state (the two-toggle cards)

    /// True iff `personID` is in this Click's APPROVED recognition roster — switch 1 is ON for that child.
    /// Composed from `list_click_recognised_people` (the loaded roster); a person absent from it has switch
    /// 1 OFF. This is the recognition gate read back verbatim (no separate truth source).
    func isRecognisedHere(_ personID: UUID) -> Bool {
        guard case .loaded(let rows) = state else { return false }
        return rows.contains { $0.personID == personID }
    }

    /// The DISTRIBUTE flag for a recognised child — switch 2's state. `false` for a child not in the
    /// roster (switch 2 is disabled then anyway). Fail-closed default.
    func distributes(_ personID: UUID) -> Bool {
        guard case .loaded(let rows) = state else { return false }
        return rows.first { $0.personID == personID }?.distribute ?? false
    }

    /// The recognised people in this Click that the viewer does NOT guard — the admin's "Others recognised
    /// here" curation list (`list_click_recognised_people` minus `guardedPersonIDs`). Empty for a viewer who
    /// guards everyone (or when no one's recognised). The view shows this section to an ADMIN only.
    var othersRecognisedHere: [RecognisedPersonRow] {
        guard case .loaded(let rows) = state else { return [] }
        return rows.filter { !guardedPersonIDs.contains($0.personID) }
    }

    // MARK: - Switch 1 OFF — the guardian removes their OWN child

    /// Switch-1 OFF for one of the guardian's OWN children: the existing guardian-gated `opt_out_person`
    /// revoke. One at a time; fail-loud — a failed revoke (including a non-guardian's, which the server
    /// rejects) leaves the person in the list and surfaces a message. On success the row drops locally so
    /// the list updates immediately. The guardian's other Clicks and their family-Click recognition are
    /// untouched — this opts the person out of just this one Click.
    func revoke(_ personID: UUID) async {
        guard removing == nil else { return }   // one at a time
        removing = personID
        defer { removing = nil }
        do {
            try await api.optOutPerson(clickID: clickID, personID: personID)
            dropRow(personID)
            Haptics.tap()
        } catch {
            removeFailure = "Couldn't remove this person from recognition right now. They're still recognised here — try again in a moment."
        }
    }

    // MARK: - Admin removal — curate ANOTHER guardian's recognised child

    /// The admin's roster-curation lever (migration 0053): remove a recognised person the admin does NOT
    /// guard from THIS Click. Admin-gated server-side (distinct from `revoke`, the guardian's own-child
    /// path). One at a time; fail-loud — a rejected removal (e.g. a non-admin) leaves the person in the
    /// list and surfaces a message. On success the row drops locally. Forward-only, like all revocation:
    /// it stops future recognition but can't recall photos already streamed/taken.
    func adminRemove(_ personID: UUID) async {
        guard removing == nil else { return }   // one at a time
        removing = personID
        defer { removing = nil }
        do {
            try await api.adminRemovePerson(clickID: clickID, personID: personID)
            dropRow(personID)
            Haptics.tap()
        } catch {
            removeFailure = "Couldn't remove this person from the Click right now. They're still recognised here — try again in a moment."
        }
    }

    /// Drop a person's row from the loaded list + its resolved name (after a successful remove of either
    /// kind), so the list updates immediately without a full reload.
    private func dropRow(_ personID: UUID) {
        if case .loaded(var rows) = state {
            rows.removeAll { $0.personID == personID }
            state = .loaded(rows)
        }
        resolvedNames[personID] = nil
    }

    // MARK: - Switch 2 — appear in the streamed photos (set_distribution)

    /// Switch 2: set whether one recognised child APPEARS in shared (published / streamed) copies for THIS
    /// Click (`set_distribution`). Guardian-gated server-side. OPTIMISTIC: flip the local row immediately
    /// (the Toggle reflects the intent at once), then call the RPC; on FAILURE revert to the prior value
    /// and surface `distributeFailure` fail-loud (a non-guardian's call is rejected server-side and lands
    /// here). Reverting on failure is the fail-closed discipline for the UI: the shown state must never
    /// over-claim "shared" beyond what the server actually holds. Distribution-OFF takes effect on the next
    /// published copy (the seal path reads it fresh + fail-closed); it does not reach photos already shared
    /// (revocation is forward-only), and never touches the child's recognition or My Photos clarity.
    ///
    /// Stopping the copies this Click has ALREADY published is `withdrawDistribution`, deliberately not
    /// this. A successful turn-ON clears the session `withdrawn` note, because from that moment new photos
    /// can flow again and there is something for the withdrawal control to stop once more.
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
            if distribute { withdrawn.remove(personID) }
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
                ? "Couldn't turn sharing (streaming) on for this dependent right now. Their setting is unchanged — try again in a moment."
                : "Couldn't turn sharing (streaming) off for this dependent right now. Their setting is unchanged — try again in a moment."
        }
    }

    // MARK: - Withdrawal — stop handing out what this Click already published

    /// Stop onward delivery of the photos of one dependent this Click has ALREADY published
    /// (`withdraw_distribution`). Guardian-gated server-side; one at a time.
    ///
    /// **This is a different act from switch 2 and the UI has to keep it that way.** Switch 2
    /// (`setDistribution`) is forward-only by explicit design — it governs the NEXT published copy and
    /// deliberately leaves the revoked marker alone. This reaches BACKWARD: the RPC advances the Click's
    /// distribution epoch and stamps the marker at the new value, so delivery-gate clause 5 refuses every
    /// blob published before this moment that has the dependent as a subject. It is immediate and waits on
    /// nobody — no admin approval, no photographer action, no pending state.
    ///
    /// **The photos are denied, not destroyed.** Each blob keeps its `live` row and its stored bytes and
    /// ages out on its own retention clock. That is deliberate: shredding could not be undone, would
    /// foreclose any later correction, and would destroy a photo other families' children are also in on
    /// one parent's tap.
    ///
    /// NOT optimistic, unlike `setDistribution`: nothing local moves until the server has committed. On
    /// success we mirror the `distribute=false` the RPC wrote in the SAME transaction — a committed fact,
    /// not a guess — so switch 2 cannot sit there still reading ON and over-claim that streaming is live.
    /// On failure the message says plainly that nothing changed, because a parent who believes a stop
    /// landed when it did not is the worst outcome this screen can produce.
    func withdrawDistribution(_ personID: UUID) async {
        guard withdrawing == nil else { return }   // one at a time
        withdrawing = personID
        defer { withdrawing = nil }
        do {
            try await api.withdrawDistribution(clickID: clickID, personID: personID)
            // Mirror the server's own paired write (withdraw_distribution sets optin.distribute = false).
            if case .loaded(var rows) = state,
               let index = rows.firstIndex(where: { $0.personID == personID }) {
                rows[index].distribute = false
                state = .loaded(rows)
            }
            withdrawn.insert(personID)
            Haptics.tap()
        } catch {
            withdrawFailure = "Couldn't stop those photos right now. Nothing has changed — the copies already streamed are still being handed out. Try again in a moment."
        }
    }
}
