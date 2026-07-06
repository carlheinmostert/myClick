import Foundation
import Combine

/// The browse-list model for Clicks (Plan 2). Loads the caller's Clicks through the narrow
/// `ClicksReadApi` seam (`list_my_clicks`, migration 0016) and exposes the list + loading +
/// error state to `ClicksListView`.
///
/// **Name resolution is delegated to the shared `ClickNameCache`** (F9 + F9b shared fix). The
/// cache is the ONE on-device name source the My Clicks Hub, the Light Table stream chip, and the
/// RingNav host all read from. In production this model uses `ClickNameCache.shared` — so a name
/// that decrypts on a roster refresh (the cold-start self-heal) reaches the Hub AND the Light
/// Table through one source. When a test or a dev rig injects fake decrypt seams, the model
/// creates a PRIVATE cache with those seams so injected data never pollutes `.shared`.
///
/// **Click names are E2EE at rest (migration 0023).** `list_my_clicks` returns each Click's name as
/// ciphertext (sealed under the Click's group key) — or nil for an unconverted legacy Click — plus a
/// `nameNeedsBackfill` flag; the server never returns a readable Click name. The cache decrypts each
/// name on-device with the held group key (a member holds it):
///   * ciphertext present, decryptable → the real name;
///   * undecryptable / legacy (nil)    → fall back to the last resolved name for that Click, or the
///                                       family-Click fixed string, or no text (fail-closed — never a
///                                       leaked placeholder for a Click the account isn't a member of).
/// The view reads the resolved name via `displayName(forClick:)`, which delegates to the cache.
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

    /// The shared name cache this model delegates to. In production `.shared` (so the Hub and the
    /// Light Table read ONE name source — the F9 + F9b shared fix). In tests / rigs a PRIVATE cache
    /// carrying the injected seams, so fake data never pollutes `.shared`.
    private let cache: ClickNameCache

    /// Forward the cache's `objectWillChange` so `@ObservedObject clicks` in the Hub repaints when
    /// a name resolves on a roster refresh (F9 cold-start self-heal): `ViewfinderModel.refreshRoster`
    /// reloads `ClickNameCache.shared`, this sink re-emits the model's `objectWillChange`, and the
    /// Hub's `HubRowList` (which compares `clicks.resolvedNames` in its `==`) re-evaluates against
    /// the freshly-resolved names. Without this, the cache updating wouldn't invaliddate the Hub
    /// (the model itself didn't publish — only the cache did).
    private var cacheObservation: AnyCancellable?

    init(api: ClicksReadApi = Backend.api,
         decryptName: ((MyClickRow) async -> String?)? = nil,
         backfillName: ((MyClickRow) async -> String?)? = nil,
         pendingClickName: ((UUID) -> String?)? = nil,
         clearPendingClickName: ((UUID) -> Void)? = nil) {
        // Test/rig injection (any non-default seam) → PRIVATE cache so injected data stays isolated.
        // Production (all seams defaulted) → `.shared`, so the Hub and the Light Table read ONE name
        // source and a roster-refresh reload reaches both at once.
        let injected = decryptName != nil || backfillName != nil
            || pendingClickName != nil || clearPendingClickName != nil
        let cache = injected
            ? ClickNameCache(api: api,
                             decryptName: decryptName,
                             backfillName: backfillName,
                             pendingClickName: pendingClickName,
                             clearPendingClickName: clearPendingClickName)
            : ClickNameCache.shared
        self.cache = cache
        cacheObservation = cache.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // Hub perf: hydrate synchronously from the warm shared cache so the My Clicks sheet isn't blank for
        // ~1 s while the first network refresh runs. Tests with injected seams skip this (private empty cache).
        if !injected, !cache.rows.isEmpty {
            clicks = cache.rows
            hasLoaded = true
        }
    }

    /// True only after a load that returned zero Clicks — never while still unloaded, so the
    /// empty-state copy doesn't flash before the first fetch resolves.
    var isEmpty: Bool { hasLoaded && clicks.isEmpty }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        // Best-effort: seal the viewer's member name into every active Click they hold a group key for.
        // Covers admission while the app is running — the hub reload after admit is often the joiner's
        // first fetch, and only their device can write `set_member_name`.
        if let accountID = await Backend.auth.currentAccountID() {
            await ProfileNameModel.reconcileMemberName(accountID: accountID)
        }
        // Delegate the fetch to the shared cache so the Hub and the cache share ONE `list_my_clicks`
        // read (no divergence between the row list and the resolved names). The cache stays fail-soft
        // (keeps last-good `rows` on a blip); we surface the error here from `lastLoadFailed`.
        await cache.load()
        clicks = cache.rows
        errorMessage = cache.lastLoadFailed ? "Couldn't refresh your Clicks. Pull to try again." : nil
        hasLoaded = true
    }

    /// The fixed local display name for the account's family Click — "My Family" is plumbing copy, not
    /// a server-stored name (CLAUDE.md key domain model; the family Click is hidden from the manageable
    /// list anyway). A family Click never depends on decrypting the server name. Re-exported from
    /// `ClickNameCache` so existing call sites (`ClickDetailView`, `BackendRosterProvider`) compile
    /// unchanged — the cache is now the canonical home.
    static let familyClickDisplayName = ClickNameCache.familyClickDisplayName

    /// The resolved (decrypted-or-family) display name for a Click, or `nil` when none could be
    /// resolved (fail-closed). Delegates to the shared cache — the SAME source the Light Table
    /// stream chip and the RingNav host read, so a name that decrypts once is visible everywhere.
    ///
    /// **Pending Clicks are the deliberate exception (Clicks UX item, "Awaiting approval").** A Click
    /// the caller has only ASKED to join (state `pending`) hasn't admitted them — they hold no group
    /// key, so the name ciphertext can never decrypt. ITEM 1: when the user joined via a NAMED invite
    /// link, the friendly name was stashed locally at join time (server-blind — the link's `&c=` never
    /// touched our server), so a pending row shows the REAL name. When no link name was carried (an
    /// old token-only link), the row falls back to an honest kind title (`Peer Click`, etc.) — never a
    /// raw id fragment.
    func displayName(forClick clickID: UUID) -> String? {
        cache.displayName(forClick: clickID)
    }

    /// The resolved-name map the view reads. Delegates to the shared cache so the Hub's `HubRowList.==`
    /// (which compares this) detects a name arrival on a roster refresh and repaints (F9). Read-only
    /// here — the cache is the writer.
    var resolvedNames: [UUID: String] { cache.resolvedNames }

    /// The neutral, non-PII placeholder for a Click whose real name the caller can't see yet:
    /// `Click <first-4-of-id>`, matching the server's derived id-stub (migration 0024 / the
    /// `'Click ' || substr(replace(id::text,'-',''),1,4)` house style). Used for a pending Click the
    /// caller has asked to join but isn't admitted to (no group key) — it leaks nothing and is never a
    /// real name. Re-exported from `ClickNameCache` (the canonical home) for back-compat.
    static func idStubPlaceholder(forClick clickID: UUID) -> String {
        ClickNameCache.idStubPlaceholder(forClick: clickID)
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

    /// Locally-stashed link-carried names for pending Clicks — compared by `HubRowList` so a join-time
    /// stash repaint reaches an already-open hub without a redundant network fetch.
    var stashedPendingNames: [UUID: String] {
        cache.stashedPendingNames(for: pendingClicks.map(\.clickID))
    }
}
