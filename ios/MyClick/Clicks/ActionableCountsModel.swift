import Foundation

/// The owed-approval badge model behind the My Clicks hub (drill-down notifications design §5/§6).
///
/// Loads the SERVER-BLIND per-admin-Click pending counts via `my_actionable_counts()` (numbers only —
/// never a name, person id, or biometric) and exposes them as a `clickID -> total` map plus a grand
/// total for the My Clicks button's summed badge. A badge means "an action you owe"; it counts things
/// still undone and decrements only on resolution (§7) — never on a glance.
///
/// ## Two scopes, deliberately separate
///
/// Most owed actions are CLICK-KEYED (an admit or an opt-in approval belongs to one Click), and they
/// live in `totalByClick`. Co-guardianship requests are ACCOUNT-SCOPED — `list_guardianship_requests_for_me`
/// spans every child the caller guards, across Clicks — so they get their OWN published count
/// (`coGuardianRequests`) rather than being folded into a Click-keyed map they have no key for. Both roll
/// up into `grandTotal` so the My Clicks button badge still means "everything waiting on you in here".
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

    /// The ACCOUNT-SCOPED count of pending co-guardianship requests (#339) — second guardians asking to
    /// co-guardian a child the caller already guards. Not Click-keyed (the RPC spans every child the
    /// caller guards), so it cannot ride `totalByClick`. Drives the attention badge on the hub's My Family
    /// row, which is where the accept/decline inbox lives (top of `RosterListView`).
    @Published private(set) var coGuardianRequests = 0

    /// True once a load has resolved at least once (success or a fail that kept last-known), so the hub
    /// doesn't render a badge state before the first fetch settles.
    @Published private(set) var hasLoaded = false

    private let api: ActionableCountsApi & GuardianshipRequestApi

    init(api: ActionableCountsApi & GuardianshipRequestApi = Backend.api) {
        self.api = api
    }

    /// The summed owed-action total across every admin Click PLUS the account-scoped co-guardian requests
    /// — the number on the My Clicks button's badge. Co-guardian requests are included because the badge
    /// is a drill-down promise: the button leads to the hub, the hub's My Family row leads to the inbox.
    /// Leaving them out would make the button read `0` while a row inside it reads `1`.
    ///
    /// `0` is a real value (nothing owed) ONLY when not stale; when `isStale` the hub treats a remembered
    /// non-zero as last-known rather than a confident clear.
    var grandTotal: Int { totalByClick.values.reduce(0, +) + coGuardianRequests }

    /// The TOTAL actionable count for the app-icon badge (#362a / notification accumulation #1): the social
    /// action total (`grandTotal` — admits + approvals across admin Clicks) PLUS the Light Table's unresolved-
    /// capture count PLUS inbound Stream unseen. Light Table and Stream counts are passed in rather than owned
    /// here (this model stays the social-only source — §6). Never negative; negative inputs are clamped to 0.
    func totalActionable(lightTableCount: Int, streamUnseenCount: Int = 0) -> Int {
        grandTotal + max(0, lightTableCount) + max(0, streamUnseenCount)
    }

    /// The owed-action total for one Click — its per-row badge number (0 = no badge).
    func total(forClick clickID: UUID) -> Int { totalByClick[clickID] ?? 0 }

    /// Fetch the server-blind Click counts AND the account-scoped co-guardian request count, in parallel,
    /// and rebuild both. Fail-soft per §9: a thrown error keeps that source's last-known value and flips
    /// `isStale` rather than blanking it — never a false zero offline. `isStale` is the OR of the two:
    /// either source failing means what's on screen is last-known, not confirmed-now.
    func load() async {
        let api = self.api
        // `try?` here is the documented §9 fail-soft, not a swallowed error: the only correct response to
        // an unreachable count is to keep the last-known one and say so via `isStale`. Both reads are in
        // flight together so the badge doesn't pay two round-trips in series.
        async let countRows = try? await api.myActionableCounts()
        async let requestRows = try? await api.listGuardianshipRequestsForMe()
        let (rows, requests) = await (countRows, requestRows)

        if let rows {
            totalByClick = Dictionary(rows.map { ($0.clickID, $0.total) }, uniquingKeysWith: { _, last in last })
        }
        if let requests {
            coGuardianRequests = requests.count
        }
        // Keep the last-known values and mark them stale when EITHER read failed. The hub shows them
        // greyed; it never shows a confident `0` it can't stand behind. A later fully successful load
        // clears `isStale`.
        isStale = (rows == nil || requests == nil)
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
