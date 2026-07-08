import Foundation
import os

/// The SNAPSHOT-BACKED offline copy of the per-Click distribute/consent map (offline hardening,
/// 2026-07-08) — the `CachedHubListings` pattern applied to `list_click_recognised_people`.
///
/// Before this, the consent map lived ONLY in `LightTablePublishModel.distributeCache` (in-memory,
/// per-session): a cold OFFLINE launch had no map at all, so every subject fail-closed obscured — safe
/// but unusable, and it broke the app's offline requirement. Now the map rides the encrypted hub
/// snapshot (`ClicksHubSnapshot.distributeConsent`) with the bundle's standard 24h tolerance:
///
///   * WRITE-THROUGH: every SUCCESSFUL live read records its map here (per Click, stamped with its own
///     `fetchedAt`). A FAILED read never writes — the 57be119e never-clobber semantics extend to the
///     persisted copy: only a successful read (including a genuinely-empty one) may replace an entry.
///   * READ (offline fallback + launch hydration): an entry is served ONLY within the 24h tolerance of
///     its stamp. Within tolerance it is usable exactly like today's in-session cache — for the lens
///     preview AND the seal. Beyond tolerance it is withheld: the Click reads as NOT-LOADED, every
///     subject obscures (fail-closed), and the hub's existing staleness surface (the snapshot-driven
///     `isStale` footer) is the user-visible "why" — no new chrome.
///
/// PRIVACY: the map is `personID → Bool` — opaque ids and a consent flag, no names, no biometrics. It
/// lives inside the same AES-GCM-sealed, backup-excluded snapshot file as the rest of the hub bundle.
struct DistributeConsentSnapshot {
    private let store: ClicksHubSnapshotStore
    private let accountIDs: AccountIDProviding
    private let now: () -> Date

    init(store: ClicksHubSnapshotStore = .shared,
         accountIDs: AccountIDProviding = AuthServiceAccountIDProvider(),
         now: @escaping () -> Date = { Date() }) {
        self.store = store
        self.accountIDs = accountIDs
        self.now = now
    }

    private static let log = Logger(subsystem: "camera.myclick", category: "DistributeConsentSnapshot")

    /// Fold one SUCCESSFUL live consent read into the persisted snapshot (write-through). Never called
    /// for a failed read — the caller only reaches here with real data, so the persisted copy can only
    /// ever move from one successful read to a newer successful read (never an error artefact).
    func recordSuccessfulRead(clickID: UUID, map: [UUID: Bool]) async {
        guard let accountID = await accountIDs.currentAccountID() else { return }
        store.updateIfPresent(accountID: accountID) { snapshot in
            var consent = snapshot.distributeConsent ?? [:]
            consent[clickID] = CachedDistributeConsent(fetchedAt: now(), map: map)
            snapshot.distributeConsent = consent
        }
    }

    /// The usable persisted map for one Click — the offline fallback when the live read fails. Returns
    /// the last successful read's map iff it is within the 24h tolerance; nil otherwise (never read,
    /// expired, or no snapshot) so the caller stays fail-closed.
    func usableMap(clickID: UUID) async -> [UUID: Bool]? {
        guard let accountID = await accountIDs.currentAccountID(),
              let snapshot = store.load(accountID: accountID) else { return nil }
        guard let map = snapshot.usableDistributeConsent(for: clickID, now: now()) else { return nil }
        Self.log.notice("distribute read failed — serving snapshot consent map for Click (within tolerance)")
        return map
    }

    /// Every Click's usable (within-tolerance) persisted map — the cold-launch hydration read that
    /// seeds the publish model's `distributeCache` as LOADED before any live read lands.
    func usableMaps() async -> [UUID: [UUID: Bool]] {
        guard let accountID = await accountIDs.currentAccountID(),
              let snapshot = store.load(accountID: accountID) else { return [:] }
        return snapshot.usableDistributeConsentMaps(now: now())
    }
}
