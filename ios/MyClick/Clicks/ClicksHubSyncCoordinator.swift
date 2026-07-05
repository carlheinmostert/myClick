import Foundation
import os

/// Background sync for the Clicks Hub snapshot bundle (handover §6.3–§6.4). Fetches the hot-path RPCs,
/// persists an encrypted snapshot, and hydrates the in-memory hub caches. Never blocks capture — callers
/// invoke this from launch / foreground tasks in parallel with the camera.
@MainActor
final class ClicksHubSyncCoordinator: ObservableObject {
    /// True when the on-screen hub data is from a snapshot past its 24h window or the last sync failed.
    @Published private(set) var isStale = false

    /// True while a full bundle refresh is in flight (foreground sync or manual hub refresh).
    @Published private(set) var isSyncing = false

    /// When the snapshot was last successfully refreshed (nil until first success).
    @Published private(set) var lastSyncedAt: Date?

    private let api: ClicksReadApi & PremisesListing & ActionableCountsApi & KeyDistributionApi
    private let storagePort: StoragePort
    private let snapshotStore: ClicksHubSnapshotStore
    private let accountIDs: AccountIDProviding
    private let nameCache: ClickNameCache
    private let decryptName: (MyClickRow) async -> String?
    private let backfillName: (MyClickRow) async -> String?

    init(api: ClicksReadApi & PremisesListing & ActionableCountsApi & KeyDistributionApi = Backend.api,
         storagePort: StoragePort = Backend.storagePort,
         snapshotStore: ClicksHubSnapshotStore = .shared,
         accountIDs: AccountIDProviding = AuthServiceAccountIDProvider(),
         nameCache: ClickNameCache,
         decryptName: ((MyClickRow) async -> String?)? = nil,
         backfillName: ((MyClickRow) async -> String?)? = nil) {
        self.api = api
        self.storagePort = storagePort
        self.snapshotStore = snapshotStore
        self.accountIDs = accountIDs
        self.nameCache = nameCache
        self.decryptName = decryptName ?? { row in
            let bytes = row.nameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openClickName(bytes, forClick: row.clickID)
        }
        self.backfillName = backfillName ?? { row in
            guard let plaintext = row.namePlaintextForBackfill?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !plaintext.isEmpty else { return nil }
            guard let ciphertext = try? await Backend.crypto.sealClickName(plaintext, forClick: row.clickID) else {
                return nil
            }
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

    static let shared = ClicksHubSyncCoordinator(nameCache: ClickNameCache.shared)

    private static let log = Logger(subsystem: "camera.myclick", category: "ClicksHubSync")

    /// Load persisted snapshot into memory caches synchronously on cold launch — hub paints immediately.
    func hydrateFromDisk(accountID: UUID) {
        guard let snapshot = snapshotStore.load(accountID: accountID) else {
            isStale = false
            lastSyncedAt = nil
            return
        }
        nameCache.hydrate(from: snapshot)
        lastSyncedAt = snapshot.fetchedAt
        isStale = !snapshot.isFresh
    }

    /// Full bundle refresh from the server. Fail-soft: keeps last snapshot + stale flag on error.
    func sync(accountID: UUID? = nil) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        let resolvedAccountID: UUID?
        if let accountID {
            resolvedAccountID = accountID
        } else {
            resolvedAccountID = await accountIDs.currentAccountID()
        }
        guard let resolvedAccountID else { return }
        do {
            let snapshot = try await fetchBundle(accountID: resolvedAccountID)
            try snapshotStore.save(snapshot)
            nameCache.hydrate(from: snapshot)
            lastSyncedAt = snapshot.fetchedAt
            isStale = false
        } catch {
            Self.log.error(
                "clicks hub sync failed (keeping last snapshot): \(String(describing: error), privacy: .public)")
            if let existing = snapshotStore.load(accountID: resolvedAccountID) {
                nameCache.hydrate(from: existing)
                lastSyncedAt = existing.fetchedAt
                isStale = true
            } else {
                isStale = true
            }
        }
    }

    // MARK: - Bundle fetch

    private func fetchBundle(accountID: UUID) async throws -> ClicksHubSnapshot {
        async let clicksTask = api.listMyClicks()
        async let premisesTask = api.listMyPremises()
        async let countsTask = api.myActionableCounts()

        let clicks = try await clicksTask
        let premises = try await premisesTask
        let countsRows = try await countsTask
        let actionableCounts = Dictionary(countsRows.map { ($0.clickID, $0.total) }, uniquingKeysWith: { _, last in last })

        let resolvedNames = await resolveClickNames(for: clicks)
        let captureEligible = clicks.filter { $0.canCapture && $0.state == .active }
        var perClickCapture: [UUID: ClickCaptureCache] = [:]
        for click in captureEligible {
            do {
                async let wrapsTask = storagePort.fetchMyGroupKeyWraps(clickID: click.clickID)
                async let rosterTask = storagePort.fetchRosterCiphertext(clickID: click.clickID)
                let wraps = try await wrapsTask
                let roster = try await rosterTask
                perClickCapture[click.clickID] = ClickCaptureCache(wraps: wraps, roster: roster)
            } catch {
                Self.log.error(
                    "capture cache fetch failed for one Click (skipped): \(String(describing: error), privacy: .public)")
            }
        }

        let revision = Self.clientRevision(clicks: clicks, premises: premises, capture: perClickCapture)
        return ClicksHubSnapshot(
            accountID: accountID,
            serverRevision: revision,
            clicks: clicks,
            resolvedClickNames: resolvedNames,
            premises: premises,
            actionableCounts: actionableCounts,
            perClickCapture: perClickCapture)
    }

    private func resolveClickNames(for rows: [MyClickRow]) async -> [UUID: String] {
        var resolved: [UUID: String] = [:]
        for row in rows {
            if row.category == .family {
                resolved[row.clickID] = ClickNameCache.familyClickDisplayName
                continue
            }
            if let name = await decryptName(row) {
                resolved[row.clickID] = name
                continue
            }
            if row.state == .pending { continue }
            if row.nameNeedsBackfill, let name = await backfillName(row) {
                resolved[row.clickID] = name
            }
        }
        return resolved
    }

    /// Client-side revision until `get_my_clicks_hub_revision` lands server-side (slice 6).
    private static func clientRevision(clicks: [MyClickRow],
                                       premises: [PremisesRow],
                                       capture: [UUID: ClickCaptureCache]) -> String {
        var hasher = Hasher()
        hasher.combine(clicks.count)
        for click in clicks {
            hasher.combine(click.clickID)
            hasher.combine(click.canCapture)
            hasher.combine(click.state.rawValue)
            hasher.combine(click.memberCount)
        }
        hasher.combine(premises.count)
        for row in premises { hasher.combine(row.premisesID) }
        hasher.combine(capture.count)
        for (clickID, cache) in capture {
            hasher.combine(clickID)
            hasher.combine(cache.groupKeyWraps.count)
            hasher.combine(cache.rosterCiphertext.count)
        }
        return "client-\(hasher.finalize())"
    }
}
