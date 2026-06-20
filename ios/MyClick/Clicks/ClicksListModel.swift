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

    init(api: ClicksReadApi = Backend.api,
         decryptName: ((MyClickRow) async -> String?)? = nil) {
        self.api = api
        self.decryptName = decryptName ?? { row in
            let bytes = row.nameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openClickName(bytes, forClick: row.clickID)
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
    /// decrypt the ciphertext, else keep the last resolved name (so a transient decrypt miss doesn't
    /// blank a name already shown). Builds the `resolvedNames` map the view reads. Never sends or holds
    /// a server plaintext name; a Click whose name can't resolve simply has no entry (fail-closed).
    private func resolveNames() async {
        var resolved = resolvedNames   // keep already-resolved names as the fallback for a transient miss
        for row in clicks {
            if row.category == .family {
                resolved[row.clickID] = Self.familyClickDisplayName
                continue
            }
            if let name = await decryptName(row) {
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
    func displayName(forClick clickID: UUID) -> String? {
        resolvedNames[clickID]
    }
}
