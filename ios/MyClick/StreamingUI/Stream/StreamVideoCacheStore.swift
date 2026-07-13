import Foundation

// MARK: - StreamVideoCacheStore — the protected on-disk cache for decrypted received videos (X71)
//
// PARALLEL to `StreamDisplayCacheStore` (the stills display cache), but for the video branch of
// `StreamViewModel.ensureDecryptedForDisplay`. WHY it exists: a received video has NO on-disk cache today — a
// decrypted movie lives only in the in-memory `decryptedVideoURLs` map, which is dropped on Stream exit
// (`discardAllDecryptedVideos`). So RE-ENTERING the Stream re-runs the full 8-24 MB AES-GCM decrypt of the
// movie every time — the perf / thermal cost this store removes. On a cache hit the movie plays straight from
// disk: NO relay fetch, NO group-key recovery, NO crypto.
//
// KEYED BY RELAY VERSION — the file is named `<blobID>-v<version>.mov`, so a re-blur-in-place (the relay bumps
// the per-blob CAS version, PROTOCOL §8.x / must-fix 4) MISSES the old file and re-decrypts at the new version;
// a stale-version copy is never served. `pruneOtherVersions` drops the superseded sibling once the new version
// lands, and `shred` (retract) removes every version for a blob.
//
// PRIVACY / AT-REST POSTURE: the cached bytes are the SAME already-obscured render movie that
// `materializeValidatedMovie` writes to the shorter-lived `stream-receive-*.mov` temp — never a sealed
// original, never an unconsented face. Each file is written through `FileProtection.writeProtected`
// (`NSFileProtectionComplete` + iCloud/iTunes backup exclusion), identical to the temp path and the stills
// cache. The cache directory is ALSO backup-excluded. This store owns no keys and never decrypts — the model
// hands it plaintext-writable target URLs; the write itself is done by `FileProtection.writeProtected`.
//
// DISTINCT FROM THE TEMPS: this cache lives under `<ApplicationSupport>/streamvideocache` and PERSISTS across
// Stream exits and cold relaunch, whereas `stream-receive-*.mov` temps live in the system temp dir and are
// removed on Stream exit. `StreamViewModel.discardVideo` skips any URL inside this directory precisely so the
// cache survives an exit.
final class StreamVideoCacheStore {

    /// The cache root: `<ApplicationSupport>/streamvideocache`. One `.mov` per (blob, version).
    private let directory: URL

    /// Soft ceiling on the cache's total size. Videos are large (8-24 MB each), so an unbounded cache is a real
    /// disk footgun; `enforceSizeCap` evicts oldest-first (by modification date) after each store to keep the
    /// cache bounded. Generous enough that eviction is rare in normal use (a cache hit is the common path).
    private let maxTotalBytes: Int

    private static let fileSuffix = ".mov"

    init(directory: URL, maxTotalBytes: Int = 600 * 1024 * 1024) {
        self.directory = directory
        self.maxTotalBytes = maxTotalBytes
    }

    /// Open the production video cache at `<ApplicationSupport>/streamvideocache`, creating (and backup-excluding)
    /// the directory. Returns nil fail-soft when Application Support is unavailable — the model then falls back to
    /// the legacy in-memory-only temp path (no cache, correctness unaffected).
    static func openDefault() -> StreamVideoCacheStore? {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            var dir = base.appendingPathComponent("streamvideocache", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // Belt-and-suspenders backup exclusion on the directory itself; every FILE is also individually
            // excluded on write via `FileProtection.writeProtected`.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
            return StreamVideoCacheStore(directory: dir)
        } catch {
            return nil
        }
    }

    // MARK: Paths

    /// The deterministic file name for a (blob, version) — version-keyed so a re-blur never collides with the
    /// superseded copy.
    private func fileName(for blobID: BlobID, version: Int) -> String {
        "\(blobID.uuidString)-v\(version)\(Self.fileSuffix)"
    }

    /// The WRITE destination for a (blob, version). `materializeValidatedMovie` writes the validated movie
    /// straight here (protected) on a decrypt miss, so the cache file IS the playback URL — no extra copy.
    func targetURL(for blobID: BlobID, version: Int) -> URL {
        directory.appendingPathComponent(fileName(for: blobID, version: version))
    }

    /// The cached playback URL for a (blob, version) IFF a file exists at that exact version (a hit); nil on a
    /// miss or a version mismatch. A cheap `fileExists` stat — no decrypt, no decode.
    func cachedURL(for blobID: BlobID, version: Int) -> URL? {
        let url = targetURL(for: blobID, version: version)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// True when `url` lives inside this cache directory — the discriminator `discardVideo` uses to leave cache
    /// files in place on Stream exit while still removing transient temps.
    func contains(url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path
    }

    // MARK: Lifecycle

    /// After a new version lands, drop any OTHER-version copy of the same blob (the superseded re-blur input).
    /// Best-effort (a stale file left behind is caught by the size-cap sweep) — never fails the display path.
    func pruneOtherVersions(_ blobID: BlobID, keeping version: Int) {
        let keep = fileName(for: blobID, version: version)
        let prefix = "\(blobID.uuidString)-v"
        for name in contents() where name.hasPrefix(prefix) && name != keep {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Crypto-hygiene shred of EVERY cached version for a blob — called on retract, mirroring the stills cache's
    /// `shred`. FAIL-LOUD: if any file for the blob survives removal, throw `ShredError` so the caller logs it and
    /// the next sweep retries (no silent fallback — the retract must be able to claim the on-device copy is gone).
    /// Idempotent on an already-absent blob.
    func shred(_ blobID: BlobID) throws {
        let prefix = "\(blobID.uuidString)-v"
        for name in contents() where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
        let survivors = contents().filter { $0.hasPrefix(prefix) }
        guard survivors.isEmpty else { throw ShredError(blobID: blobID, survivors: survivors) }
    }

    struct ShredError: Error { let blobID: BlobID; let survivors: [String] }

    /// Keep the cache under `maxTotalBytes` by evicting oldest-first (by modification date). Run after each store.
    /// A file whose bytes are currently being played is safe to unlink on APFS (the open handle keeps it readable
    /// until closed), and the generous cap makes such an eviction rare. Best-effort.
    func enforceSizeCap() {
        var entries: [(url: URL, size: Int, modified: Date)] = []
        var total = 0
        for name in contents() {
            let url = directory.appendingPathComponent(name)
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = values?.fileSize ?? 0
            let modified = values?.contentModificationDate ?? .distantPast
            entries.append((url, size, modified))
            total += size
        }
        guard total > maxTotalBytes else { return }
        for entry in entries.sorted(by: { $0.modified < $1.modified }) {
            guard total > maxTotalBytes else { break }
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    private func contents() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }
}
