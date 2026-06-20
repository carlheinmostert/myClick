import Foundation

/// The shared model behind the two exposure-pill surfaces (Clicks UX pass items 4/5): the Family
/// screen's person cards (a pill per real Click each person is opted into) and the Clicks list's rows
/// (a pill per one of the caller's people opted into that Click). Both read the SAME flat rows from
/// `list_my_people_click_exposure` (migration 0019) and slice them differently — by person, by Click —
/// so there is one read, not two.
///
/// **Names are E2EE at rest (migration 0020).** The read returns each person's name as ciphertext
/// (or nil for an unconverted legacy row) plus a `nameNeedsBackfill` flag; the server never returns a
/// readable name. After the load, `resolveNames()` decrypts each row's name on-device:
///   * ciphertext present  → decrypt with the person's content key (recovered from the row's Click);
///   * undecryptable        → FAIL-CLOSED, then fall back to the device's LOCAL roster name (the
///                            device is the source of truth for names it enrolled, spec §5.5);
///   * legacy (nil/backfill) → use the LOCAL roster name directly (no server plaintext is ever sent).
/// The Click-list person pill reads the resolved name via `displayName(forPersonID:)`; a person with
/// no resolvable name simply shows no pill text (never a leaked placeholder).
///
/// **Fail soft, never blank.** The pills are a calm secondary detail on a screen that already works
/// without them (the roster and the Clicks list both render from their own loads). A failed exposure
/// read therefore must NOT blank or block either screen: it keeps the last-good map and silently leaves
/// it as-is. This is NOT a load-bearing feature failing silently — the load-bearing data (roster, Click
/// list) has its own fail-loud path; this is a decorative overlay whose absence reads as "not shared
/// anywhere real", which is the correct calm default. (Aligned with `ClicksListModel`'s "keep last-good
/// on a blip", minus the error banner, because there is no banner surface for a per-row pill.)
@MainActor
final class PeopleExposureModel: ObservableObject {
    /// The flat exposure rows from the last successful load (empty before the first, or when the caller
    /// has shared no one into any real Click). The two computed slices below derive from this.
    @Published private(set) var rows: [PersonClickExposureRow] = []
    /// Resolved (decrypted-or-local) display names per person id, filled by `resolveNames()` after a
    /// load. A person absent here has no resolvable name (fail-closed); the surface shows no pill text.
    @Published private(set) var resolvedNames: [UUID: String] = [:]
    @Published private(set) var hasLoaded = false

    private let api: PeopleExposureReadApi
    /// Decrypt one row's name ciphertext on-device, or `nil` (fail-closed) when it can't be opened.
    /// Default wires `CryptoCore.openOwnedDisplayName` against the shared backend crypto.
    private let decryptName: (PersonClickExposureRow) async -> String?
    /// The device's LOCAL roster name for a person id (the source of truth for names it enrolled), used
    /// for legacy/unconverted rows and as the fail-closed fallback. Default reads the shared roster.
    private let localName: (UUID) -> String?

    init(api: PeopleExposureReadApi = Backend.api,
         decryptName: ((PersonClickExposureRow) async -> String?)? = nil,
         localName: ((UUID) -> String?)? = nil) {
        self.api = api
        self.decryptName = decryptName ?? { row in
            // Decrypt with the person's content key recovered from the row's Click. Fail-closed: any
            // problem (not entitled, tampered ciphertext, crypto not bootstrapped) yields nil.
            let bytes = row.personNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openOwnedDisplayName(bytes, forOwnedPerson: row.personID, inClick: row.clickID)
        }
        self.localName = localName ?? { id in
            // The local roster holds the plaintext name on the enrolling device (encrypted at rest
            // there) — the source of truth for names the device enrolled. Same accessor pattern the
            // Clicks surfaces already use (`RosterStore.production().all()`).
            RosterStore.production().all().first(where: { $0.id == id })?.name
        }
    }

    func load() async {
        do {
            rows = try await api.listMyPeopleClickExposure()
            await resolveNames()
        } catch {
            // Fail soft: keep the last-good map (or stay empty), so neither host screen blanks on a blip.
            // The pills are decorative; the load-bearing data on both screens has its own fail-loud path.
        }
        hasLoaded = true
    }

    /// Resolve every row's display name on-device: decrypt the ciphertext, or fall back to the local
    /// roster name for a legacy/unconverted row or a fail-closed decrypt. Builds the `resolvedNames`
    /// map the Click-list person pill reads. Never sends or holds a server plaintext name.
    private func resolveNames() async {
        var resolved: [UUID: String] = [:]
        for row in rows {
            if resolved[row.personID] != nil { continue }   // one name per person; rows repeat per Click
            if row.nameNeedsBackfill {
                // Legacy row: the server has no ciphertext yet. Use the device's local roster name.
                if let local = localName(row.personID) { resolved[row.personID] = local }
            } else if let name = await decryptName(row) {
                resolved[row.personID] = name
            } else if let local = localName(row.personID) {
                // Fail-closed on decrypt, but the device enrolled this person → its local name is correct.
                resolved[row.personID] = local
            }
            // else: no resolvable name → absent from the map; the surface shows no pill text (no leak).
        }
        resolvedNames = resolved
    }

    /// The resolved (decrypted-or-local) display name for a person, or `nil` when none could be resolved
    /// (fail-closed). The Click-list person pill reads this; an absent name shows no pill text.
    func displayName(forPersonID personID: UUID) -> String? {
        resolvedNames[personID]
    }

    // MARK: - Item 4 slice — by person (Family-screen person cards)

    /// The real Clicks one person (by id) is opted into, ordered as the read returned them (by Click
    /// creation). Empty ⇒ the person is in no real Click; the card shows the calm "Only in My Family"
    /// state. Used by `RosterListView`'s person row.
    func clicks(forPerson personID: UUID) -> [PersonClickExposureRow] {
        rows.filter { $0.personID == personID }
    }

    // MARK: - Item 5 slice — by Click (Clicks-list rows)

    /// The caller's own people opted into one Click (by id), ordered by their RESOLVED name. Empty ⇒ the
    /// caller has shared no one into this Click; the row shows "No one of yours here yet". Used by
    /// `ClicksListView`'s Click row. Rows whose name didn't resolve sort last (empty key).
    func people(inClick clickID: UUID) -> [PersonClickExposureRow] {
        rows.filter { $0.clickID == clickID }
            .sorted { (displayName(forPersonID: $0.personID) ?? "").localizedCaseInsensitiveCompare(displayName(forPersonID: $1.personID) ?? "") == .orderedAscending }
    }
}
