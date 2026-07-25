import Foundation
import os

/// The persisted record of deliberately-deleted person ids — the half of the "delete must purge the
/// server" fix that tells a DELIBERATE delete apart from a REINSTALL gap, AND the durable INTENT record
/// that drives an unfinished server purge to completion.
///
/// ## Why this exists
///
/// `RosterAuthority.rehydrateFromServerIfNeeded` (#473) heals the local roster after a reinstall: any
/// person the server still owns but the local roster lost is rebuilt and re-persisted. That heal cannot,
/// on its own, tell "I reinstalled and my roster.json was wiped" (rebuild them) apart from "I deliberately
/// deleted this person and the server purge hasn't confirmed yet" (do NOT rebuild them). Without a durable
/// marker, a delete whose server purge failed — or that raced a relaunch — would be silently resurrected
/// by the next heal. This tombstone is that durable marker.
///
/// ## It is an INTENT record, not a completion receipt
///
/// The original version stored a bare set of ids and nothing else, so a delete whose `delete_person` RPC
/// FAILED left the person invisible locally but fully live on the server — embedding, opt-in and key wrap
/// intact — and the camera went on recognising them by name, permanently, because nothing anywhere ever
/// re-attempted the purge. That is a FAIL-OPEN and it shipped (device-confirmed 2026-07-20).
///
/// Each id therefore carries a `PurgeState`:
///
///   - `.pendingPurge` — the server purge is NOT confirmed. `RosterAuthority.reconcilePendingPurges`
///     re-calls `delete_person` for exactly these ids at launch, on foreground, and on reconnect.
///     `delete_person` is idempotent by construction (it returns silently when the person is already
///     gone), so a redundant retry is safe and cheap.
///   - `.purgeConfirmed` — the RPC returned success, so no retry is owed. The entry is NOT dropped at that
///     moment: it lingers, still blocking the heal, until the server's own roster stops listing the id
///     (`rehydrateFromServerIfNeeded`'s prune). That extra step is what makes the guard robust to a stale
///     read of the server roster between the successful purge and the next heal.
///
/// `contains` — the resurrection guard every heal path calls — is true in BOTH states. State selects who
/// retries; it never weakens the guard.
///
/// ## Contract
///
///   - `record` stamps an id as deliberately deleted and `.pendingPurge`; the heal then SKIPS it (never
///     publishes, never persists) until the server purge is confirmed.
///   - `markPurgeConfirmed` flips a recorded id to `.purgeConfirmed` — called ONLY after the server RPC
///     returns success. Never on a local write.
///   - It MUST survive launches: a relaunch before the purge RPC succeeds must still find the id here, or
///     the heal resurrects the person AND the retry is lost. So it is written to disk (Application
///     Support), excluded from backup.
///   - `remove` prunes an id once the server no longer returns it (the purge is observed complete) — the
///     tombstone has done its job and should not linger forever.
///
/// ## On-disk format and the legacy file
///
/// Written as a versioned envelope (`{"version": 2, "entries": [...]}`). Installs that predate this fix
/// hold the ORIGINAL bare `[UUID]` array; `load` accepts that shape and migrates it forward with every id
/// read as `.pendingPurge`. Unconfirmed is the only safe reading of a legacy entry — we cannot know whether
/// those purges landed, and re-running an idempotent purge costs one no-op RPC whereas assuming success
/// re-opens exactly the fail-open above. A decode that THREW on the legacy shape would silently empty the
/// resurrection guard on every existing install, which is worse than the bug this fixes.
///
/// ## What it is NOT
///
/// This is NOT biometric data. It is a small set of opaque person UUIDs the owner chose to delete — no
/// face vectors, no names, no captures. It is therefore stored as plain JSON (not encrypted): a leaked
/// tombstone reveals only "this device deleted some person whose id was X", which is meaningless without
/// the (separately-encrypted, separately-purged) roster. It IS excluded from iCloud backup, matching the
/// roster's on-device-only posture.
final class DeletionTombstone: @unchecked Sendable {
    private static let log = Logger(subsystem: "camera.myclick", category: "DeletionTombstone")

    /// How far a deliberate delete has got on the SERVER. Local removal is not represented here at all —
    /// it has already happened by the time an entry exists.
    enum PurgeState: String, Codable, Sendable {
        /// The `delete_person` RPC has not returned success for this id. The reconciler owes it a retry.
        case pendingPurge
        /// The RPC returned success. No retry owed; the entry stays only as the heal guard until the
        /// server's roster stops listing the id and `remove` prunes it.
        case purgeConfirmed
    }

    /// Serialises read/modify/write so two deletes (or a delete racing a heal-driven prune, or the
    /// reconciler racing either) never lose an entry. The whole file is tiny (a handful of UUIDs), so a
    /// coarse lock is simplest and correct.
    private let lock = NSLock()
    private let fileURL: URL
    private var entries: [UUID: PurgeState]

    /// Build over an explicit file (tests pass a temp URL); production defaults to a fixed file in the
    /// same Application Support directory the roster lives in, so the two share a backup/protection posture.
    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("deletion-tombstone.json")
        self.entries = Self.load(from: self.fileURL)
    }

    /// True when this id was deliberately deleted and its tombstone has not been pruned — the heal must
    /// skip it. TRUE IN BOTH STATES by design: a confirmed purge still blocks the heal until the server's
    /// own roster agrees the person is gone.
    func contains(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return entries[id] != nil
    }

    /// A snapshot of every tombstoned id, in either state. This is the set the heal's prune walks.
    func all() -> Set<UUID> {
        lock.lock(); defer { lock.unlock() }
        return Set(entries.keys)
    }

    /// The ids whose server purge is NOT confirmed — exactly the work `RosterAuthority.reconcilePendingPurges`
    /// drives to completion. Empty is the healthy resting state.
    func pendingPurgeIDs() -> Set<UUID> {
        lock.lock(); defer { lock.unlock() }
        return Set(entries.filter { $0.value == .pendingPurge }.keys)
    }

    /// The recorded state of an id, or `nil` when it is not tombstoned. Mostly a test/diagnostic read.
    func state(of id: UUID) -> PurgeState? {
        lock.lock(); defer { lock.unlock() }
        return entries[id]
    }

    /// Stamp an id as deliberately deleted, purge NOT yet confirmed. Persisted immediately so a crash right
    /// after a delete still keeps both the tombstone and the outstanding retry (the load-bearing durability
    /// property).
    ///
    /// Idempotent for an already-`.pendingPurge` id (no redundant write). An id that was `.purgeConfirmed`
    /// is RE-ARMED to `.pendingPurge`: reaching a second delete for the same id means the person is back in
    /// the local roster somehow, so the earlier confirmation no longer describes the current server state.
    func record(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard entries[id] != .pendingPurge else { return }
        entries[id] = .pendingPurge
        save()
    }

    /// Flip a recorded id to `.purgeConfirmed` — called ONLY when the server purge RPC returned success.
    ///
    /// A no-op for an id we never tombstoned: this method reports on an intent already on file, it does not
    /// invent one. Also a no-op when already confirmed (no redundant write). The entry is deliberately kept
    /// rather than dropped — `remove` is the only thing that prunes, and only on the server's own word.
    func markPurgeConfirmed(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard let current = entries[id], current != .purgeConfirmed else { return }
        entries[id] = .purgeConfirmed
        save()
    }

    /// Prune an id once the server's roster no longer lists it (the purge is OBSERVED complete, not merely
    /// reported). Idempotent: an unknown id is a no-op. Persisted immediately.
    func remove(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard entries[id] != nil else { return }
        entries.removeValue(forKey: id)
        save()
    }

    // MARK: - Persistence (caller holds `lock`)

    /// The on-disk envelope. Versioned so a later shape change is a decode branch rather than a wipe.
    private struct Persisted: Codable {
        struct Entry: Codable {
            let id: UUID
            let state: PurgeState
        }
        let version: Int
        let entries: [Entry]
    }

    /// The current envelope version. v1 was the bare `[UUID]` array (no envelope at all).
    private static let currentVersion = 2

    /// Atomically write the current entries. PRECONDITION: the caller holds `lock`. Fail-soft: a write blip
    /// is logged loudly but never thrown — losing one tombstone write must not crash a delete; the next
    /// successful heal/prune reconciles, and the worst case is a re-recordable resurrection the user can
    /// re-delete. (We deliberately do not fail loud here: the alternative — aborting a delete because a
    /// metadata file couldn't be written — is worse than a best-effort marker.)
    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let doc = Persisted(
                version: Self.currentVersion,
                entries: entries
                    .map { Persisted.Entry(id: $0.key, state: $0.value) }
                    // Stable order so the file does not churn on every rewrite of the same content.
                    .sorted { $0.id.uuidString < $1.id.uuidString })
            let data = try JSONEncoder().encode(doc)
            // `.atomic` writes to a temp file then renames, so a crash mid-write never leaves a torn file.
            try data.write(to: fileURL, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = fileURL
            try? url.setResourceValues(values)
        } catch {
            Self.log.error(
                "tombstone save failed (the marker is best-effort; a heal may resurrect a deleted person, and an owed server purge may be lost, until re-deleted): \(String(describing: error), privacy: .public)")
        }
    }

    /// Read the entries from disk, accepting BOTH the current envelope and the original bare-array file.
    ///
    /// A missing file is a legitimately-empty tombstone (first launch / never deleted anyone). A
    /// present-but-corrupt file is logged and treated as empty rather than crashing — the tombstone is a
    /// forward-looking guard, not an authoritative store, so starting empty is safe.
    ///
    /// LEGACY MIGRATION (load-bearing): a file written before purge state existed is a bare `[UUID]` JSON
    /// array. Every id in it is read as `.pendingPurge`, because a legacy entry carries no evidence its
    /// purge ever landed and the whole defect being fixed is an unretried purge. The cost of being wrong in
    /// that direction is one idempotent no-op RPC per id; the cost of the other direction is the fail-open
    /// returning. Nothing here throws on the old shape — that would empty the resurrection guard on every
    /// existing install.
    private static func load(from url: URL) -> [UUID: PurgeState] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        if let doc = try? decoder.decode(Persisted.self, from: data) {
            return Dictionary(doc.entries.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        }
        if let legacy = try? decoder.decode([UUID].self, from: data) {
            log.log(
                "tombstone: migrating \(legacy.count, privacy: .public) legacy id(s) forward as purge-unconfirmed (a legacy entry carries no proof its server purge landed; the reconciler will re-run the idempotent purge)")
            return Dictionary(legacy.map { ($0, PurgeState.pendingPurge) }, uniquingKeysWith: { first, _ in first })
        }
        log.error("tombstone file present but unreadable; treating as empty (a forward-looking guard, not authoritative)")
        return [:]
    }
}
