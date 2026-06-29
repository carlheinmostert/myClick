import Foundation

/// The browse-list model for Clicks (Plan 2). Loads the caller's Clicks through the narrow
/// `ClicksReadApi` seam (`list_my_clicks`, migration 0016) and exposes the list + loading +
/// error state to `ClicksListView`.
///
/// **Click names are E2EE at rest (migration 0023).** `list_my_clicks` returns each Click's name as
/// ciphertext (sealed under the Click's group key) — or nil for an unconverted legacy Click — plus a
/// `nameNeedsBackfill` flag; the server never returns a readable Click name. After the load,
/// `resolveNames()` decrypts each name on-device with the held group key (a member holds it):
///   * ciphertext present, decryptable → the real name;
///   * undecryptable / legacy (nil)    → fall back to the last resolved name for that Click, or the
///                                       family-Click fixed string, or no text (fail-closed — never a
///                                       leaked placeholder for a Click the account isn't a member of).
/// The view reads the resolved name via `displayName(forClick:)`.
///
/// **Legacy Click-name backfill (migration 0024).** A legacy Click (`nameNeedsBackfill == true`) has no
/// ciphertext, so `openClickName` returns nil and — unlike a person name, which the client backfills
/// from the LOCAL RosterStore — there is no local store to fall back to: the Click would be nameless
/// forever for its members. So `list_my_clicks` (which is MEMBER-scoped) returns the legacy plaintext in
/// `namePlaintextForBackfill` for exactly these rows; a member's client re-seals it under the held group
/// key and calls `update_click`, converting the Click in place. The plaintext reaches a MEMBER (entitled
/// to the name) to be re-sealed and NEVER a non-member (peek_invite / exposure return a derived id-stub).
/// The backfill is fail-SOFT: if the seal/write fails (not a member, no group key, transport), the
/// model simply uses the plaintext for this session and retries on the next load — it never crashes and
/// never blanks the list.
///
/// **Fail loud, but never blank on a blip.** A failed refresh sets a plain founder-voice error
/// message and keeps the last-good list, so a momentary network drop doesn't wipe the screen —
/// the error is surfaced (not swallowed), the data survives, and a pull-to-refresh retries.
/// `Backend.api` is the shared `ApiClient`, which satisfies `ClicksReadApi` via the extension in
/// ApiClient.swift; a test injects a fake.
@MainActor
final class ClicksListModel: ObservableObject {
    @Published private(set) var clicks: [MyClickRow] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var hasLoaded = false
    /// Resolved (decrypted) Click names per Click id, filled by `resolveNames()` after a load. A Click
    /// absent here has no resolvable name (fail-closed); the surface shows no name text for it. The
    /// family Click resolves to the fixed local "My Family" string and never depends on the server name.
    @Published private(set) var resolvedNames: [UUID: String] = [:]

    private let api: ClicksReadApi
    /// Decrypt one Click's name ciphertext on-device, or `nil` (fail-closed) when it can't be opened
    /// (not a member / tampered ciphertext / crypto not bootstrapped). Default wires
    /// `CryptoCore.openClickName` against the shared backend crypto.
    private let decryptName: (MyClickRow) async -> String?
    /// ITEM 1: the locally-stashed, link-carried name for a PENDING Click (server-blind, on-device),
    /// keyed by Click id — the name the invite link told the joiner before admission. Read by
    /// `displayName(forClick:)` for a pending row so it shows the real name instead of the opaque
    /// id-stub. Injectable so a test can drive it without `UserDefaults`. Defaults to
    /// `AppSettings.storedPendingClickName`.
    private let pendingClickName: (UUID) -> String?
    /// ITEM 1: drop a stashed pending name once the Click resolves a REAL decrypted name (admitted; the
    /// group key now serves the canonical name, so the stash is redundant). Injectable for tests.
    /// Defaults to `AppSettings.clearPendingClickName`.
    private let clearPendingClickName: (UUID) -> Void
    /// Backfill one legacy Click's name (migration 0024): seal the row's `namePlaintextForBackfill`
    /// under the held group key and write it via `update_click`, returning the sealed name on success or
    /// `nil` on any failure (not a member / no group key / transport — fail-SOFT, never throws). Default
    /// wires `CryptoCore.sealClickName` + the shared `ApiClient.updateClick`.
    private let backfillName: (MyClickRow) async -> String?

    init(api: ClicksReadApi = Backend.api,
         decryptName: ((MyClickRow) async -> String?)? = nil,
         backfillName: ((MyClickRow) async -> String?)? = nil,
         pendingClickName: ((UUID) -> String?)? = nil,
         clearPendingClickName: ((UUID) -> Void)? = nil) {
        self.api = api
        self.pendingClickName = pendingClickName ?? { AppSettings.storedPendingClickName(forClick: $0) }
        self.clearPendingClickName = clearPendingClickName ?? { AppSettings.clearPendingClickName(forClick: $0) }
        self.decryptName = decryptName ?? { row in
            let bytes = row.nameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openClickName(bytes, forClick: row.clickID)
        }
        self.backfillName = backfillName ?? { row in
            guard let plaintext = row.namePlaintextForBackfill?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !plaintext.isEmpty else { return nil }
            // Re-seal under the held group key (fail-loud inside the seam: a non-member / no-key throws,
            // which `try?` flattens to nil here so the model just shows the plaintext for this session).
            guard let ciphertext = try? await Backend.crypto.sealClickName(plaintext, forClick: row.clickID) else {
                return nil
            }
            // Persist the now-sealed name via update_click (a `ClickNameWriteApi` write). A write failure
            // is non-fatal: a later load retries.
            do {
                try await Backend.api.updateClick(
                    clickID: row.clickID,
                    nameCiphertextBase64: ciphertext.base64EncodedString(),
                    category: nil)
            } catch {
                return nil
            }
            return plaintext
        }
    }

    /// True only after a load that returned zero Clicks — never while still unloaded, so the
    /// empty-state copy doesn't flash before the first fetch resolves.
    var isEmpty: Bool { hasLoaded && clicks.isEmpty }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            clicks = try await api.listMyClicks()
            await resolveNames()
            errorMessage = nil
        } catch {
            // Fail loud, but keep the last-good list so the UI does not blank on a blip.
            errorMessage = "Couldn't refresh your Clicks. Pull to try again."
        }
        hasLoaded = true
    }

    /// The fixed local display name for the account's family Click — "My Family" is plumbing copy, not
    /// a server-stored name (CLAUDE.md key domain model; the family Click is hidden from the manageable
    /// list anyway). A family Click never depends on decrypting the server name.
    static let familyClickDisplayName = "My Family"

    /// Resolve every Click's display name on-device: the fixed family string for a family Click, else
    /// decrypt the ciphertext, else — for a legacy Click that needs backfill (migration 0024) — seal the
    /// MEMBER-ONLY legacy plaintext under the held group key, persist it via `update_click`, and use that
    /// name, else keep the last resolved name (so a transient miss doesn't blank a name already shown).
    /// Builds the `resolvedNames` map the view reads. Never sends or holds a server plaintext name for a
    /// non-member; a Click whose name can't resolve simply has no entry (fail-closed).
    private func resolveNames() async {
        var resolved = resolvedNames   // keep already-resolved names as the fallback for a transient miss
        for row in clicks {
            if row.category == .family {
                resolved[row.clickID] = Self.familyClickDisplayName
                continue
            }
            if let name = await decryptName(row) {
                resolved[row.clickID] = name
                // ITEM 1: a Click whose canonical name now decrypts (admitted, group key held) no longer
                // needs its link-carried pending stash — drop it so it can't shadow a later rename.
                clearPendingClickName(row.clickID)
                continue
            }
            // A PENDING Click (the caller only asked to join — no admission, no group key) must never
            // run the member-only backfill: it would seal under a key the caller doesn't hold and call
            // the member-gated `update_click`. Leave it unresolved — `displayName(forClick:)` serves the
            // neutral id-stub for a pending row instead.
            if row.state == .pending { continue }
            // No ciphertext name. If this is a legacy Click the MEMBER can re-seal (migration 0024),
            // backfill it: seal the legacy plaintext under the held group key, persist, and use it. The
            // backfill seam is fail-soft (returns nil when not a member / no key / transport), so a
            // non-member or a transient failure simply falls through to the last-good name.
            if row.nameNeedsBackfill, let name = await backfillName(row) {
                resolved[row.clickID] = name
            }
            // else: keep any prior resolved name; if none, the Click has no name text (fail-closed).
        }
        // Drop names for Clicks no longer in the list, so the map doesn't grow unbounded.
        let liveIDs = Set(clicks.map(\.clickID))
        resolvedNames = resolved.filter { liveIDs.contains($0.key) }
    }

    /// The resolved (decrypted-or-family) display name for a Click, or `nil` when none could be
    /// resolved (fail-closed). The view reads this; an absent name shows no name text.
    ///
    /// **Pending Clicks are the deliberate exception (Clicks UX item, "Awaiting approval").** A Click
    /// the caller has only ASKED to join (state `pending`) hasn't admitted them — they hold no group
    /// key, so the name ciphertext can never decrypt. ITEM 1: when the user joined via a NAMED invite
    /// link, the friendly name was stashed locally at join time (server-blind — the link's `&c=` never
    /// touched our server), so a pending row shows the REAL name. Only when no link name was carried (an
    /// old token-only link) does the row fall back to the neutral, non-PII id-stub `Click <first-4-of-id>`
    /// — the same derived handle the server hands non-members elsewhere (migration 0024). Either way it
    /// leaks nothing and never shows another person's name.
    func displayName(forClick clickID: UUID) -> String? {
        if let resolved = resolvedNames[clickID] { return resolved }
        // A pending membership holds no group key. Prefer the link-carried name stashed at join time
        // (ITEM 1), else fall back to the neutral id-stub so the row still reads as a real "you asked to
        // join this" entry, never a blank.
        if let row = clicks.first(where: { $0.clickID == clickID }), row.state == .pending {
            if let stashed = pendingClickName(clickID) { return stashed }
            return Self.idStubPlaceholder(forClick: clickID)
        }
        return nil
    }

    /// The neutral, non-PII placeholder for a Click whose real name the caller can't see yet:
    /// `Click <first-4-of-id>`, matching the server's derived id-stub (migration 0024 / the
    /// `'Click ' || substr(replace(id::text,'-',''),1,4)` house style). Used for a pending Click the
    /// caller has asked to join but isn't admitted to (no group key) — it leaks nothing and is never a
    /// real name. Static + pure so the view and tests agree on one format.
    static func idStubPlaceholder(forClick clickID: UUID) -> String {
        let hex = clickID.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "Click \(hex.prefix(4))"
    }

    /// The caller's REAL (non-family) Clicks they are an ACTIVE member of — the openable rows. The
    /// family Click is implicit plumbing and is filtered out here (Clicks UX item 2), so the count,
    /// the rows, and the empty state all agree.
    var activeClicks: [MyClickRow] {
        clicks.filter { $0.category != .family && $0.state == .active }
    }

    /// The caller's REAL (non-family) Clicks they have only ASKED to join (state `pending`) — shown as
    /// "Awaiting approval" rows that are NOT openable (no group key held; opening would error). Family
    /// Clicks are auto-joined and never pending here, but we keep the filter for symmetry with
    /// `activeClicks` so the two slices never overlap.
    var pendingClicks: [MyClickRow] {
        clicks.filter { $0.category != .family && $0.state == .pending }
    }
}
