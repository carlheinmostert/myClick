import Foundation
import os

/// The persisted record of deliberately-deleted person ids — the half of the "delete must purge the
/// server" fix that tells a DELIBERATE delete apart from a REINSTALL gap.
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
/// ## Contract
///
///   - `record` stamps an id as deliberately deleted; the heal then SKIPS it (never publishes, never
///     persists) until the server purge is confirmed.
///   - It MUST survive launches: a relaunch before the purge RPC succeeds must still find the id here, or
///     the heal resurrects the person. So it is written to disk (Application Support), excluded from backup.
///   - `remove` prunes an id once the server no longer returns it (the purge is confirmed) — the tombstone
///     has done its job and should not linger forever.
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

    /// Serialises read/modify/write so two deletes (or a delete racing a heal-driven prune) never lose an
    /// entry. The whole file is tiny (a handful of UUIDs), so a coarse lock is simplest and correct.
    private let lock = NSLock()
    private let fileURL: URL
    private var ids: Set<UUID>

    /// Build over an explicit file (tests pass a temp URL); production defaults to a fixed file in the
    /// same Application Support directory the roster lives in, so the two share a backup/protection posture.
    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("deletion-tombstone.json")
        self.ids = Self.load(from: self.fileURL)
    }

    /// True when this id was deliberately deleted and its server purge is not yet confirmed — the heal must
    /// skip it.
    func contains(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ids.contains(id)
    }

    /// A snapshot of every tombstoned id.
    func all() -> Set<UUID> {
        lock.lock(); defer { lock.unlock() }
        return ids
    }

    /// Stamp an id as deliberately deleted. Idempotent (a re-record is a no-op). Persisted immediately so a
    /// crash right after a delete still keeps the tombstone (the load-bearing durability property).
    func record(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard !ids.contains(id) else { return }
        ids.insert(id)
        save()
    }

    /// Prune an id once its server purge is confirmed (the server no longer returns it). Idempotent: an
    /// unknown id is a no-op. Persisted immediately.
    func remove(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard ids.contains(id) else { return }
        ids.remove(id)
        save()
    }

    // MARK: - Persistence (caller holds `lock`)

    /// Atomically write the current set. PRECONDITION: the caller holds `lock`. Fail-soft: a write blip is
    /// logged loudly but never thrown — losing one tombstone write must not crash a delete; the next
    /// successful heal/prune reconciles, and the worst case is a re-recordable resurrection the user can
    /// re-delete. (We deliberately do not fail loud here: the alternative — aborting a delete because a
    /// metadata file couldn't be written — is worse than a best-effort marker.)
    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Array(ids))
            // `.atomic` writes to a temp file then renames, so a crash mid-write never leaves a torn file.
            try data.write(to: fileURL, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = fileURL
            try? url.setResourceValues(values)
        } catch {
            Self.log.error(
                "tombstone save failed (the marker is best-effort; a heal may resurrect a deleted person until re-deleted): \(String(describing: error), privacy: .public)")
        }
    }

    /// Read the set from disk. A missing file is a legitimately-empty tombstone (first launch / never
    /// deleted anyone). A present-but-corrupt file is logged and treated as empty rather than crashing —
    /// the tombstone is a forward-looking guard, not an authoritative store, so starting empty is safe.
    private static func load(from url: URL) -> Set<UUID> {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let decoded = try? JSONDecoder().decode([UUID].self, from: data) else {
            log.error("tombstone file present but unreadable; treating as empty (a forward-looking guard, not authoritative)")
            return []
        }
        return Set(decoded)
    }
}
