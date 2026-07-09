import Foundation

/// The owed-approval badge model behind the My Clicks hub (drill-down notifications design §5/§6).
///
/// Loads the SERVER-BLIND per-admin-Click pending counts via `my_actionable_counts()` (numbers only —
/// never a name, person id, or biometric) and exposes them as a `clickID -> total` map plus a grand
/// total for the My Clicks button's summed badge. A badge means "an action you owe"; it counts things
/// still undone and decrements only on resolution (§7) — never on a glance.
///
/// ## Freshness (§8) and offline (§9)
///
/// The hub recomputes on three moments: app-foreground, the surface appearing, and optimistically right
/// after the user acts (`decrement(clickID:)`). On a failed fetch this model keeps the LAST-KNOWN counts
/// and sets `isStale = true` — it NEVER collapses an unreachable count to a confident zero (a fresh `0`
/// offline would lie). The hub renders a stale badge greyed/hollow so the user sees it is remembered,
/// not fresh. The Light Table count is local and lives elsewhere; this model is the SOCIAL family only.
@MainActor
final class ActionableCountsModel: ObservableObject {
    /// `clickID -> owed-action total` (pendingAdmits + pendingApprovals) for each Click the caller
    /// admins. A Click absent here owes nothing (or the caller isn't its admin). The hub badges a row
    /// only when its total is > 0.
    @Published private(set) var totalByClick: [UUID: Int] = [:]

    /// True after a fetch FAILED while a prior value was held — the counts on screen are last-known, not
    /// fresh. Drives the hub's greyed/hollow stale badge styling (§9). Cleared on the next successful load.
    @Published private(set) var isStale = false

    /// True once a load has resolved at least once (success or a fail that kept last-known), so the hub
    /// doesn't render a badge state before the first fetch settles.
    @Published private(set) var hasLoaded = false

    private let api: ActionableCountsApi

    init(api: ActionableCountsApi = Backend.api) {
        self.api = api
    }

    /// The summed owed-action total across every admin Click — the number on the My Clicks button's
    /// badge. `0` is a real value (nothing owed) ONLY when not stale; when `isStale` the hub treats a
    /// remembered non-zero as last-known rather than a confident clear.
    var grandTotal: Int { totalByClick.values.reduce(0, +) }

    /// The TOTAL actionable count for the app-icon badge (#362a + #668): the social owed total (`grandTotal` —
    /// admits + approvals across admin Clicks) PLUS the Light Table's **attention** count (items awaiting
    /// tap→read→OK), which lives on `LightTableSession.attentionCount` and so is passed in rather than owned
    /// here (this model stays the social-only source — §6). The App scene sums the two and writes it to the
    /// app icon on background. Never negative; a `lightTableCount` < 0 is clamped to 0 so a bad caller can't
    /// underflow the badge.
    func totalActionable(lightTableCount: Int) -> Int {
        grandTotal + max(0, lightTableCount)
    }

    /// The owed-action total for one Click — its per-row badge number (0 = no badge).
    func total(forClick clickID: UUID) -> Int { totalByClick[clickID] ?? 0 }

    /// Fetch the server-blind counts and rebuild the map. Fail-soft per §9: a thrown error keeps the
    /// last-known map and flips `isStale` rather than blanking it — never a false zero offline.
    func load() async {
        do {
            let rows = try await api.myActionableCounts()
            totalByClick = Dictionary(rows.map { ($0.clickID, $0.total) }, uniquingKeysWith: { _, last in last })
            isStale = false
        } catch {
            // Fail-soft (§9): keep the last-known counts, mark them stale. The hub shows them greyed; it
            // never shows a confident `0` it can't stand behind. A later successful load clears `isStale`.
            isStale = true
        }
        hasLoaded = true
    }

    /// Optimistically drop one Click's owed total by `by` right after the user resolves an item (§8
    /// moment 3), so the badge responds immediately without waiting for a round-trip. The next `load()`
    /// reconciles to authoritative server state. Never goes below zero.
    func decrement(clickID: UUID, by: Int = 1) {
        guard let current = totalByClick[clickID] else { return }
        totalByClick[clickID] = max(0, current - by)
    }
}
