import Foundation

// MARK: - ArmedClicksStore — durable persistence for the Light Table's sticky ARMED intent (K28)
//
// Arming a Click on the Light Table (turning a publish/stream destination band on) must be STICKY: not just
// across paging between photos (already the case — see `LightTablePublishModel` INV-1), but across SURFACE
// NAVIGATION (leaving the table and coming back rebuilds the `@StateObject` publish model from scratch) AND
// across the app being KILLED and reopened. Before K28 the armed set lived only in memory, so both of those
// forgot it.
//
// What we persist is ONLY the user's ARMED INTENT — the opaque set of Click UUIDs (plus the My Photos
// pseudo-id) the user has switched on. Nothing sensitive: no names, no faces, no crypto — just ids the server
// already vends the account. The intent is deliberately NOT pruned to the currently-valid destinations at
// write time: a transient gate (e.g. K14 offline gating emptying the active streaming targets) narrows the
// EFFECTIVE armed set for as long as the gate holds, but the durable INTENT survives and re-applies the moment
// the destinations come back. Stale ids (a Click the user has since left) are ignored gracefully when the
// effective set is derived against live memberships — see `LightTablePublishModel`.
//
// Idiom: `UserDefaults.standard` string array under a single stable key, matching the app's other small
// UI-preference persistence (AppNotificationRegistrar, PremisesEditor `@AppStorage`, the developer overrides
// in AppSettings). Injectable so tests can pass an isolated suite.

struct ArmedClicksStore {

    /// The single stable defaults key. One armed-intent set per device install; the effective set is derived
    /// per session against the account's live streaming memberships, so ids that belong to a since-switched
    /// account simply never match a valid destination and are dropped on derive (never surfaced, never armed).
    static let defaultsKey = "lightTable.armedClickIntent.v1"

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = ArmedClicksStore.defaultsKey) {
        self.defaults = defaults
        self.key = key
    }

    /// Load the persisted armed intent. Malformed / non-UUID entries are skipped (no silent crash, no silent
    /// swap): a corrupt entry just doesn't restore an arm.
    func load() -> Set<UUID> {
        guard let raw = defaults.array(forKey: key) as? [String] else { return [] }
        return Set(raw.compactMap(UUID.init(uuidString:)))
    }

    /// Write the current armed intent. Called on every arm/disarm change. Sorted for a stable on-disk order
    /// (aids diffing / debugging; order is not semantically meaningful — it is a set).
    func save(_ ids: Set<UUID>) {
        let raw = ids.map(\.uuidString).sorted()
        defaults.set(raw, forKey: key)
    }
}
