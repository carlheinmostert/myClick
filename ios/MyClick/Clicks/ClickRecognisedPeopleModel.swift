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

    private let clickID: UUID
    private let api: RecognisedPeopleApi
    /// Decrypt one person's name ciphertext on-device (via the Click group key → content key), or `nil`
    /// (fail-closed). Default wires `CryptoCore.openRecognisedPersonName`. Injectable for tests.
    private let decryptName: (RecognisedPersonRow) async -> String?

    init(clickID: UUID,
         api: RecognisedPeopleApi = Backend.api,
         decryptName: ((RecognisedPersonRow) async -> String?)? = nil) {
        self.clickID = clickID
        self.api = api
        let clickIDForDecrypt = clickID
        self.decryptName = decryptName ?? { row in
            let nameBytes = row.displayNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            let wrapBytes = row.wrappedContentKeyBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            #if DEBUG
            // TEMP DEBUG (NOT for merge): surface WHY a name won't open, shown in the row in place of the
            // neutral placeholder, so a device tester can read the exact failure stage. Production (#else)
            // stays fail-closed nil exactly as before.
            return await Backend.crypto.debugWhyRecognisedNameFails(
                nameCiphertext: nameBytes,
                wrappedContentKey: wrapBytes,
                groupKeyVersionID: row.groupKeyVersionID,
                inClick: clickIDForDecrypt)
            #else
            return try? await Backend.crypto.openRecognisedPersonName(
                nameCiphertext: nameBytes,
                wrappedContentKey: wrapBytes,
                groupKeyVersionID: row.groupKeyVersionID,
                inClick: clickIDForDecrypt)
            #endif
        }
    }

    /// Load the Click's approved recognised people (member-gated server-side — a non-member gets an
    /// empty list), then decrypt each person's name on-device. Fails loud into `.failed`.
    func load() async {
        state = .loading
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
}
