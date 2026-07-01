import Foundation
import Combine

/// THE SHARED CLICK NAME CACHE — one on-device name source for every surface that shows a Click name
/// (the My Clicks Hub, the Light Table publish stream chip, the RingNav Light Table host, and any
/// future caller). Fixes F9 (Hub blank names on cold-start) and F9b (Light Table stream chip raw id)
/// with one resolution engine: the Hub and the Light Table read the SAME cache, so a name that
/// decrypts once is visible everywhere, and a name that hasn't decrypted yet is retried on every
/// roster refresh (which fires after the crypto bootstrap lands).
///
/// ## Why a shared cache (F9 + F9b root cause)
///
/// Before this cache, two SEPARATE name sources drifted:
///   * The Hub's `ClicksListModel` decrypted names once on its first `.task` load. If the crypto
///     wasn't bootstrapped yet at cold-start (the identity key is minted asynchronously in
///     `MyClickApp`'s launch task), every `decryptName` returned nil and the Hub stayed blank —
///     and there was no retry once the bootstrap completed (F9).
///   * The Light Table's `PublishContext.live` resolved band names from `model.contributingClicks`
///     — the LIVE recognition union ONLY. A frame's contributing Click that is no longer in the
///     union (out of premises, muted, dropped from the roster) fell back to its raw 8-char id
///     prefix (F9b). The RingNav host had the SAME live-union-only closure (the sibling call site).
///
/// The cache resolves ANY Click id the surfaces hold — the Hub's list, a frame's frozen
/// `contributingClickIDs`, the live union — to a name, independent of live-union membership, and
/// re-resolves on every `refreshRoster()` (the post-bootstrap signal) plus on Click creation / rename.
///
/// ## What it holds (nothing new vs. the old `ClicksListModel` path)
///
/// The cache loads `list_my_clicks` (the same member-scoped read the Hub used) and decrypts each
/// name on-device with the held group key (`CryptoCore.openClickName`). It carries the SAME
/// fail-closed + legacy-backfill + pending-link-name semantics `ClicksListModel` had — lifted
/// verbatim so no behaviour changes. The server never sees a plaintext name; a non-member holds no
/// group key so their decrypt returns nil and the Click shows no name (never a leaked placeholder).
///
/// ## `.shared` vs. a private instance
///
/// `.shared` is the app-wide instance: `ViewfinderModel.refreshRoster()` reloads it on every roster
/// refresh (the cold-start self-heal), and `CreateClickView` / `ClickDetailView` reload it on
/// creation / rename so a fresh Click's name reaches the Light Table without a relaunch. The Hub's
/// `ClicksListModel` uses `.shared` in production (so the Hub and the Light Table read ONE source),
/// and creates a PRIVATE cache when a test or a dev rig injects fake decrypt seams (so injected
/// data never pollutes `.shared`).
///
/// ## On-device only; no crypto / data-flow contract change
///
/// This is a UI/cache refactor only. The decrypt path, the fail-closed contract, and the
/// server-blind read are unchanged — `ClicksListModel`'s logic is lifted into the cache, not
/// rewritten. No PROTOCOL.md / ADR / "what we store" change.
@MainActor
final class ClickNameCache: ObservableObject {

    // MARK: - Single source of truth

    /// The app-wide instance. `ViewfinderModel.refreshRoster()` reloads it on every roster refresh
    /// (the cold-start self-heal), and Click creation / rename reload it so a fresh name reaches
    /// the Light Table without a relaunch. Surfaces that show Click names resolve through this.
    static let shared = ClickNameCache()

    /// Resolved (decrypted) Click names per Click id, filled by `load()`. A Click absent here has
    /// no resolvable name (fail-closed); the surface shows no name text for it, OR the pending
    /// fallback via `displayName(forClick:)`. Published so observers (the Hub via `ClicksListModel`'s
    /// Combine forwarding, the Light Table via the host's re-render on roster refresh) repaint the
    /// moment a name lands — the F9 cold-start fix.
    @Published private(set) var resolvedNames: [UUID: String] = [:]

    /// The last-loaded Click rows (the full member-scoped `list_my_clicks` result). Surfaces that
    /// need the row metadata (category, state, pending flag for `displayName`'s fallback) read this.
    /// Published so a creation / rename that swaps the list repaints observers.
    @Published private(set) var rows: [MyClickRow] = []

    /// True when the most recent `load()` FAILED to fetch (a transport / server error). Surfaces
    /// that show their own error banner (the Hub via `ClicksListModel`) read this — the cache
    /// itself stays fail-soft (keeps last-good `rows` + `resolvedNames`) and never surfaces UI.
    @Published private(set) var lastLoadFailed = false

    // MARK: - Injectable seams (mirrors `ClicksListModel` — lifted verbatim)

    private let api: ClicksReadApi
    private let decryptName: (MyClickRow) async -> String?
    private let pendingClickName: (UUID) -> String?
    private let clearPendingClickName: (UUID) -> Void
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

    // MARK: - Load (the shared refresh entry point)

    /// Load `list_my_clicks` and resolve every name on-device. Idempotent + fail-soft: a thrown
    /// read keeps the last-good `rows` + `resolvedNames` (so a network blip doesn't blank the
    /// Hub) and sets `lastLoadFailed` so a caller that surfaces its own error can. Called by
    /// `ViewfinderModel.refreshRoster()` on every roster refresh (the cold-start self-heal —
    /// re-runs after the crypto bootstrap lands), by `ClicksListModel.load()` (the Hub's own
    /// refresh, which delegates the fetch here so the Hub and the cache share ONE read), and on
    /// Click creation / rename (the live-update path).
    func load() async {
        F9bDebug.log("cache.load.start", hypothesisId: "H1/H4/H5",
                     payload: ["source": "shared", "caller": String(describing: type(of: self))])
        do {
            rows = try await api.listMyClicks()
            F9bDebug.log("cache.load.rowsFetched", hypothesisId: "H1/H3/H4",
                         payload: ["count": rows.count,
                                   "ids": rows.map { F9bDebug.short($0.clickID) }],
                         dedupeKey: "cache.load.rowsFetched")
            await resolveNames()
            lastLoadFailed = false
            F9bDebug.resetDedupe()
            F9bDebug.log("cache.load.done", hypothesisId: "H1/H5",
                         payload: ["resolvedCount": resolvedNames.count,
                                   "resolved": resolvedNames.map { ["id": F9bDebug.short($0.key), "name": $0.value] }],
                         dedupeKey: "cache.load.done")
        } catch {
            // Fail-soft: keep last-good rows + names so the surfaces don't blank on a blip. The
            // caller surfaces its own error if it cares (ClicksListModel sets its errorMessage from
            // `lastLoadFailed`); the cache itself never shows UI.
            lastLoadFailed = true
            F9bDebug.log("cache.load.failed", hypothesisId: "H1",
                         payload: ["error": String(describing: error)])
        }
    }

    // MARK: - Name resolution (lifted from ClicksListModel.resolveNames — unchanged semantics)

    /// Resolve every Click's display name on-device: the fixed family string for a family Click,
    /// else decrypt the ciphertext, else — for a legacy Click that needs backfill (migration 0024)
    /// — seal the MEMBER-ONLY legacy plaintext under the held group key, persist it via
    /// `update_click`, and use that name, else keep the last resolved name (so a transient miss
    /// doesn't blank a name already shown). Builds `resolvedNames`. Never sends or holds a server
    /// plaintext name for a non-member; a Click whose name can't resolve simply has no entry
    /// (fail-closed). The pending-Click path is handled by `displayName(forClick:)`'s fallback.
    private func resolveNames() async {
        var resolved = resolvedNames   // keep already-resolved names as the fallback for a transient miss
        for row in rows {
            if row.category == .family {
                resolved[row.clickID] = Self.familyClickDisplayName
                continue
            }
            if let name = await decryptName(row) {
                resolved[row.clickID] = name
                clearPendingClickName(row.clickID)
                continue
            }
            if row.state == .pending { continue }
            if row.nameNeedsBackfill, let name = await backfillName(row) {
                resolved[row.clickID] = name
            }
            // else: keep any prior resolved name; if none, the Click has no name text (fail-closed).
        }
        let liveIDs = Set(rows.map(\.clickID))
        resolvedNames = resolved.filter { liveIDs.contains($0.key) }
    }

    // MARK: - Display name (lifted from ClicksListModel.displayName — unchanged semantics)

    /// The resolved (decrypted-or-family) display name for a Click, or `nil` when none could be
    /// resolved (fail-closed). The surface reads this; an absent name shows no name text — EXCEPT
    /// a pending Click, which falls back to the link-carried name (if any) or the neutral id-stub.
    ///
    /// This is the resolver the Light Table stream chip and the RingNav host now call instead of
    /// the live-union-only lookup (F9b): a frame's contributing Click that's no longer in the live
    /// union still resolves to its name here, because the cache holds ALL the account's Clicks, not
    /// just the live union.
    func displayName(forClick clickID: UUID) -> String? {
        let resolved = resolvedNames[clickID]
        if let resolved { return resolved }
        if let row = rows.first(where: { $0.clickID == clickID }), row.state == .pending {
            if let stashed = pendingClickName(clickID) { return stashed }
            return Self.idStubPlaceholder(forClick: clickID)
        }
        // The failure path the F9b bug is about: id is NOT in resolvedNames and NOT a pending row.
        // Log it (deduped per id) so the device log shows exactly which id the Light Table asked for
        // and got nil — distinguishing H3 (id not in `rows` at all) from H5 (decrypt not done).
        let inRows = rows.contains { $0.clickID == clickID }
        F9bDebug.log("cache.displayName.nil", hypothesisId: inRows ? "H5" : "H3",
                     payload: ["asked": F9bDebug.short(clickID),
                               "inRows": inRows,
                               "rowsCount": rows.count,
                               "resolvedCount": resolvedNames.count],
                     dedupeKey: "cache.displayName.nil:\(F9bDebug.short(clickID))")
        return nil
    }

    // MARK: - Shared constants (re-exported by ClicksListModel for back-compat)

    /// The fixed local display name for the account's family Click — "My Family" is plumbing copy,
    /// not a server-stored name. A family Click never depends on decrypting the server name.
    static let familyClickDisplayName = "My Family"

    /// The neutral, non-PII placeholder for a Click whose real name the caller can't see yet:
    /// `Click <first-4-of-id>`, matching the server's derived id-stub (migration 0024). Used for a
    /// pending Click the caller has asked to join but isn't admitted to (no group key) — it leaks
    /// nothing and is never a real name. Static + pure so the view and tests agree on one format.
    static func idStubPlaceholder(forClick clickID: UUID) -> String {
        let hex = clickID.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "Click \(hex.prefix(4))"
    }
}
