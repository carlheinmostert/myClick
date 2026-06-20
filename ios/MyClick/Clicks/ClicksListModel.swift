import Foundation

/// The browse-list model for Clicks (Plan 2). Loads the caller's Clicks through the narrow
/// `ClicksReadApi` seam (`list_my_clicks`, migration 0016) and exposes the list + loading +
/// error state to `ClicksListView`.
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

    private let api: ClicksReadApi

    init(api: ClicksReadApi = Backend.api) {
        self.api = api
    }

    /// True only after a load that returned zero Clicks — never while still unloaded, so the
    /// empty-state copy doesn't flash before the first fetch resolves.
    var isEmpty: Bool { hasLoaded && clicks.isEmpty }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            clicks = try await api.listMyClicks()
            errorMessage = nil
        } catch {
            // Fail loud, but keep the last-good list so the UI does not blank on a blip.
            errorMessage = "Couldn't refresh your Clicks. Pull to try again."
        }
        hasLoaded = true
    }
}
