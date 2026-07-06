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

    /// True when there is no persisted hub bundle and live sync has not succeeded — show connect copy.
    @Published private(set) var needsConnectToLoad = false

    /// Set when the most recent `sync()` failed, so the hub can surface a visible "refresh failed" message
    /// instead of the old silent fallback (the log-only catch that left the spinner as the only signal).
    /// Cleared on the next successful sync. NOT cleared merely by starting a new sync — it should keep
    /// showing the last failure until either a fresh success clears it or a fresh failure replaces it.
    @Published private(set) var lastSyncError: Error?

    private let api: ClicksReadApi & PremisesListing & ActionableCountsApi & KeyDistributionApi & ClicksHubRevisionApi
    private let storagePort: StoragePort
    private let snapshotStore: ClicksHubSnapshotStore
    private let accountIDs: AccountIDProviding
    private let nameCache: ClickNameCache
    private let decryptName: (MyClickRow) async -> String?
    private let backfillName: (MyClickRow) async -> String?
    /// The account whose snapshot this coordinator last hydrated or synced.
    private var activeAccountID: UUID?

    init(api: ClicksReadApi & PremisesListing & ActionableCountsApi & KeyDistributionApi & ClicksHubRevisionApi = Backend.api,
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

    /// Governance RPCs (admit/remove/rotate/approve) require a fresh hub sync within the 24h window.
    var adminActionsAllowed: Bool {
        #if DEBUG
        if let forced = Self.testForcedAdminActionsAllowed { return forced }
        #endif
        guard let activeAccountID,
              let snapshot = snapshotStore.load(accountID: activeAccountID) else { return false }
        return snapshot.isFresh && !isStale
    }

    #if DEBUG
    /// DEBUG-only test seam. When set, `adminActionsAllowed` returns this value verbatim, letting a
    /// unit test that drives a model against the `.shared` freshness gate arrange a "recent sync"
    /// (true) or a "stale/offline" (false) precondition without seeding an encrypted disk snapshot for
    /// the shared coordinator. Production behaviour is untouched — the override compiles out of release
    /// builds, and the real snapshot-freshness check runs whenever it is `nil` (the default).
    nonisolated(unsafe) static var testForcedAdminActionsAllowed: Bool?
    #endif

    /// Load persisted snapshot into memory caches synchronously on cold launch — hub paints immediately.
    func hydrateFromDisk(accountID: UUID) {
        activeAccountID = accountID
        guard let snapshot = snapshotStore.load(accountID: accountID) else {
            isStale = false
            lastSyncedAt = nil
            needsConnectToLoad = true
            return
        }
        nameCache.hydrate(from: snapshot)
        lastSyncedAt = snapshot.fetchedAt
        isStale = !snapshot.isFresh
        needsConnectToLoad = false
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
        activeAccountID = resolvedAccountID

        if let existing = snapshotStore.load(accountID: resolvedAccountID),
           let bumped = await extendSnapshotIfRevisionUnchanged(existing: existing, accountID: resolvedAccountID) {
            try? snapshotStore.save(bumped)
            nameCache.hydrate(from: bumped)
            lastSyncedAt = bumped.fetchedAt
            isStale = false
            needsConnectToLoad = false
            lastSyncError = nil
            return
        }

        do {
            let snapshot = try await fetchBundle(accountID: resolvedAccountID)
            try snapshotStore.save(snapshot)
            nameCache.hydrate(from: snapshot)
            lastSyncedAt = snapshot.fetchedAt
            isStale = false
            needsConnectToLoad = false
            lastSyncError = nil
        } catch {
            Self.log.error(
                "clicks hub sync failed (keeping last snapshot): \(String(describing: error), privacy: .public)")
            // Fail-loud: surface the failure to the UI, not just the log. This does NOT replace the
            // fail-soft snapshot fallback below (we still show the last-known data) — it adds a visible
            // "the refresh you just asked for didn't happen" signal the hub can render.
            lastSyncError = error
            if let existing = snapshotStore.load(accountID: resolvedAccountID) {
                nameCache.hydrate(from: existing)
                lastSyncedAt = existing.fetchedAt
                isStale = true
                needsConnectToLoad = false
            } else {
                isStale = true
                needsConnectToLoad = true
            }
        }
    }

    // MARK: - Bundle fetch

    private func extendSnapshotIfRevisionUnchanged(existing: ClicksHubSnapshot,
                                                   accountID: UUID) async -> ClicksHubSnapshot? {
        guard let revisionRow = try? await api.getMyClicksHubRevision() else { return nil }
        guard revisionRow.revision == existing.serverRevision else { return nil }
        let now = Date()
        return ClicksHubSnapshot(
            accountID: accountID,
            fetchedAt: now,
            serverRevision: existing.serverRevision,
            clicks: existing.clicks,
            resolvedClickNames: existing.resolvedClickNames,
            premises: existing.premises,
            actionableCounts: existing.actionableCounts,
            perClickCapture: existing.perClickCapture,
            personNames: existing.personNames)
    }

    private func fetchBundle(accountID: UUID) async throws -> ClicksHubSnapshot {
        async let clicksTask = api.listMyClicks()
        async let premisesTask = api.listMyPremises()
        async let countsTask = api.myActionableCounts()
        async let revisionTask = api.getMyClicksHubRevision()

        let clicks = try await clicksTask
        let premises = try await premisesTask
        let countsRows = try await countsTask
        let revisionRow = try await revisionTask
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

        return ClicksHubSnapshot(
            accountID: accountID,
            serverRevision: revisionRow.revision,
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
}

/// Client-side gate for admin governance actions when the hub bundle is stale (handover slice 9).
@MainActor
enum ClicksHubFreshnessGate {
    struct Blocked: LocalizedError {
        let action: String
        var errorDescription: String? {
            "Connect and refresh your Clicks before you \(action). Admin changes need a recent sync."
        }
    }

    static func requireFreshForAdmin(action: String) throws {
        guard ClicksHubSyncCoordinator.shared.adminActionsAllowed else {
            throw Blocked(action: action)
        }
    }
}
