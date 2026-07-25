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
    /// Resolved Click names per Click id, filled by `resolveNames()` after a load. The Click name is
    /// E2EE at rest (migration 0023): decryptable only when the caller is a member of the Click (holds
    /// the group key). When the caller guards a person opted into a Click they are NOT a member of, the
    /// name can't be decrypted — the row falls back to the non-PII server placeholder (a 'Click <stub>'
    /// label, never a leaked real name). The family Click never appears here (the read excludes it).
    @Published private(set) var resolvedClickNames: [UUID: String] = [:]
    @Published private(set) var hasLoaded = false

    private let api: PeopleExposureReadApi
    /// Decrypt one row's person-name ciphertext on-device, or `nil` (fail-closed) when it can't be
    /// opened. Default wires `CryptoCore.openOwnedDisplayName` against the shared backend crypto.
    private let decryptName: (PersonClickExposureRow) async -> String?
    /// Decrypt one row's CLICK-name ciphertext on-device (under the held group key), or `nil`
    /// (fail-closed) when it can't be opened — e.g. the caller is not a member of that Click. Default
    /// wires `CryptoCore.openClickName` against the shared backend crypto.
    private let decryptClickName: (PersonClickExposureRow) async -> String?
    /// The device's LOCAL roster name for a person id (the source of truth for names it enrolled), used
    /// for legacy/unconverted rows and as the fail-closed fallback. Default reads the shared roster.
    private let localName: (UUID) -> String?

    init(api: PeopleExposureReadApi = Backend.api,
         decryptName: ((PersonClickExposureRow) async -> String?)? = nil,
         decryptClickName: ((PersonClickExposureRow) async -> String?)? = nil,
         localName: ((UUID) -> String?)? = nil) {
        self.api = api
        self.decryptName = decryptName ?? { row in
            // Decrypt with the person's content key recovered from the row's Click. Fail-closed: any
            // problem (not entitled, tampered ciphertext, crypto not bootstrapped) yields nil.
            let bytes = row.personNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openOwnedDisplayName(bytes, forOwnedPerson: row.personID, inClick: row.clickID)
        }
        self.decryptClickName = decryptClickName ?? { row in
            // Decrypt the Click name with the held group key (a member holds it). Fail-closed: a caller
            // who guards a person in a Click they don't belong to holds no group key → nil → placeholder.
            let bytes = row.clickNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openClickName(bytes, forClick: row.clickID)
        }
        self.localName = localName ?? { id in
            // The local roster holds the plaintext name on the enrolling device (encrypted at rest
            // there) — the source of truth for names the device enrolled. Same accessor pattern the
            // Clicks surfaces already use (`RosterStore.production().all()`). This view-scoped default
            // mints a fresh store per lookup: a pure warm READ, safe post-DP3 (the destructive §4.8
            // reconcile is launch-scoped now, never a construction side effect), so it can never shred
            // an in-flight enrolment sidecar.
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

    /// Resolve every row's PERSON and CLICK display names on-device. The person name decrypts under the
    /// content key (or falls back to the local roster); the Click name decrypts under the held group
    /// key (or falls back to the non-PII server placeholder — never a leaked real name). Builds the two
    /// resolved maps the pill surfaces read. Never sends or holds a server plaintext person name.
    private func resolveNames() async {
        var resolved: [UUID: String] = [:]
        var resolvedClicks: [UUID: String] = [:]
        for row in rows {
            // PERSON name (one per person; rows repeat per Click).
            if resolved[row.personID] == nil {
                if row.nameNeedsBackfill {
                    // Legacy row: the server has no ciphertext yet. Use the device's local roster name.
                    if let local = localName(row.personID) { resolved[row.personID] = local }
                } else if let name = await decryptName(row) {
                    resolved[row.personID] = name
                } else if let local = localName(row.personID) {
                    // Fail-closed on decrypt, but the device enrolled this person → its local name is correct.
                    resolved[row.personID] = local
                }
                // else: no resolvable name → absent; the surface shows no pill text (no leak).
            }
            // CLICK name (one per Click). Decrypt under the held group key; on a fail-closed miss (the
            // caller isn't a member of this Click), fall back to the non-PII placeholder the server
            // returned — a 'Click <id-stub>' label, never a real name the caller isn't entitled to.
            if resolvedClicks[row.clickID] == nil {
                if let clickName = await decryptClickName(row) {
                    resolvedClicks[row.clickID] = clickName
                } else {
                    resolvedClicks[row.clickID] = row.clickNamePlaceholder
                }
            }
        }
        resolvedNames = resolved
        resolvedClickNames = resolvedClicks
    }

    /// The resolved (decrypted-or-local) display name for a person, or `nil` when none could be resolved
    /// (fail-closed). The Click-list person pill reads this; an absent name shows no pill text.
    func displayName(forPersonID personID: UUID) -> String? {
        resolvedNames[personID]
    }

    /// The resolved Click name for a Click id: the decrypted name when the caller is a member (holds
    /// the group key), else the non-PII server placeholder. Never `nil` for a row that loaded (the
    /// placeholder is always present), so the person-card pill always has a label.
    func clickDisplayName(forClickID clickID: UUID) -> String {
        resolvedClickNames[clickID] ?? ""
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
