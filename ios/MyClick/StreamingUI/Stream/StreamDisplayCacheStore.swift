import Foundation
import CryptoKit

/// Fail-loud when an explicit user Love/Hide action targets a blob with no cached sidecar yet.
enum StreamDisplayCacheStoreError: Error {
    case sidecarNotCached(BlobID)
}

// MARK: - StreamDisplayCacheStore — the encrypted on-disk DISPLAY cache for the Stream feed
//
// A near-clone of `EncryptedPocketStore` (the proven §8 / ADR-0006 / ADR-0008 capture-pocket posture),
// keyed by `BlobID`, holding ONE downsampled display blob + one TTL/version-bearing sidecar per entry.
// It composes the EXISTING `EncryptedBlobStore` + `BlobCrypto`, with a small per-entry journal modelled on
// `PocketJournal`. See PROTOCOL.md §8 (the on-device encrypted store) and the NEW §8.x (Encrypted on-disk
// display cache).
//
// WHY: the Stream feed's decrypted display images live in memory only (`StreamViewModel.decryptedImages`)
// and are lost on cold relaunch, so every photo re-fetches from the relay (signed-URL + full-ciphertext
// download) and re-decrypts. This persists downsampled display copies on disk ENCRYPTED, so a cache hit on
// relaunch needs NO network and NO group-key recovery.
//
// POSTURE (identical to §8):
//   - Directory `<ApplicationSupport>/displaycache` (a SIBLING of the pocket; Application Support, NOT
//     Caches — Caches is OS-evictable and we want deterministic, crypto-shredded eviction).
//   - Per entry: `<blobid>.display.enc` (the downsampled ~1024px JPEG, sealed under a FRESH per-file content
//     key) + `<blobid>.meta.enc` (the sealed sidecar: the wrappedContentKey under the DEVICE cache store
//     key, the blobID, cachedAt, expiresAt, lastReadAt, and a VERSION fingerprint — see must-fix 4).
//   - Device cache store key: a `KeychainStoreKeyProvider` with a DISTINCT service/account
//     (`com.myclick.displaycache` / `device-store-key`) so the cache key drops INDEPENDENTLY of the
//     pocket's `com.myclick.pocket` key — the cache can be wiped without touching the pocket and vice
//     versa. Device-bound (kSecAttrAccessibleWhenUnlockedThisDeviceOnly, non-synchronizable), NOT Secure
//     Enclave — matching the shipped §8 posture.
//   - `NSFileProtectionComplete` + backup exclusion are replicated in EVERY write path (free from
//     `EncryptedBlobStore` / the journal `upsert`).
//
// DIFFERENCES FROM §8 (the pocket), called out explicitly:
//   - A SINGLE load-bearing blob per entry (the display copy) — the pocket has three (orig/render/thumb).
//   - It PERSISTS ACROSS LAUNCH as a cache; the pocket persists undecided review state. A cache MISS is a
//     normal, non-fatal outcome (the feed simply re-fetches); a pocket miss after a commit is a defect.
//   - An ACTIVE TTL/version sweep that DELETES: `read` and `reconcile` crypto-shred expired / version-stale
//     entries. The pocket never deletes on its own (`staleItems` only reports).
//   - A SIZE CAP + LRU eviction (must-fix 3): Application Support is NOT OS-evicted, so the cache caps
//     itself and evicts the least-recently-used entries through the SAME crypto-shred path.
//   - RECEIVER-SIDE INVALIDATION (must-fix 1): `reconcile(liveBlobIDs:now:)` crypto-shreds every cached
//     entry NOT in the freshly-listed live set OR past its expiry — this is the PRIMARY retract/expiry path
//     for a RECEIVER (the owner's `retract` is outbound-only; a receiver only learns of a retract/expiry by
//     a blob vanishing from `listAllStreams`).
//
// FAIL-LOUD on SHRED (must-fix 2, no silent fallbacks): every SHRED path (reconcile, retract, TTL sweep,
// eviction) raises `StoreError.shredIncomplete` if either file survives. Cache POPULATION (`store` on a
// display miss) is the only path that MAY stay soft (display is non-load-bearing; the loud path is the
// Download act). A shred is NEVER swallowed with `try?`.
@MainActor
final class StreamDisplayCacheStore {
    private let blobs: EncryptedBlobStore
    private let journal: DisplayCacheJournal
    private let storeKey: SymmetricKey
    private let directory: URL

    /// The cache's TTL (must-fix / should-fix): a single named constant. An entry's effective expiry is the
    /// MIN of the relay entry's own `expiresAt` and `cachedAt + cacheTTL`, so a cache copy never outlives
    /// either the relay blob's retention window or this local ceiling.
    ///
    /// ADR-0021 decision A (smart pocket — persistence by default): this local ceiling is the relay's MAX
    /// retention TTL, so `effectiveExpiry = min(relay expires_at, cachedAt + 90d)` keeps the relay's OWN
    /// `expires_at` the binding constraint in normal operation — a local copy can NEVER live longer than the
    /// relay would have served it (a copy never outlives the relay retention it was published under). The
    /// `min(...)` formula is unchanged; only this constant moves from the old 7-day display-cache TTL to the
    /// 90-day relay ceiling, flipping the receive cache from a ~7-day scratch to the full relay-life pocket.
    static let cacheTTL: TimeInterval = 90 * 24 * 3600   // 90 days — the relay's MAX retention TTL

    /// The default byte cap of the on-disk cache (must-fix 3). Application Support is NOT OS-evicted, so the
    /// cache caps itself; once a `store` would push the total over this, LRU eviction crypto-shreds the
    /// least-recently-used entries (by `lastReadAt`, falling back to `cachedAt`) until it fits.
    ///
    /// ADR-0021 Slice 1: raised from 500 MB to 2 GB now the cache keeps photos for their full relay life. The
    /// literal is `Int` and well within Int64 range on the 64-bit-only deployment targets.
    static let maxBytes: Int = 2 * 1024 * 1024 * 1024   // 2 GB

    /// The default entry-COUNT cap of the on-disk cache (ADR-0021 Slice 1). A second bound alongside `maxBytes`
    /// so a feed of many small photos can't accumulate unbounded entries under the byte cap; `enforceSizeCap`
    /// evicts LRU until BOTH the byte total AND the entry count fit.
    static let maxCount: Int = 20_000

    /// The effective byte cap for THIS instance — `maxBytes` in production; a test may inject a tiny cap to
    /// exercise LRU eviction deterministically.
    private let byteCap: Int

    /// The effective entry-COUNT cap for THIS instance — `maxCount` in production; a test may inject a tiny
    /// cap to exercise count-bounded LRU eviction deterministically (mirrors `byteCap`).
    private let countCap: Int

    init(directory: URL, keyProvider: StoreKeyProviding,
         byteCap: Int = StreamDisplayCacheStore.maxBytes,
         countCap: Int = StreamDisplayCacheStore.maxCount) throws {
        self.directory = directory
        self.storeKey = try keyProvider.storeKey()
        self.blobs = try EncryptedBlobStore(directory: directory)
        self.journal = DisplayCacheJournal(directory: directory, storeKey: storeKey)
        self.byteCap = byteCap
        self.countCap = countCap
    }

    // MARK: Read

    /// Read a cached display JPEG for `blobID`, or nil on a miss. A cache copy that is EXPIRED (past the
    /// stored `expiresAt`) is crypto-shredded and treated as a miss (the active TTL sweep). Updates
    /// `lastReadAt` on a hit (the LRU recency signal). Optionally version-checks against a `liveVersion`
    /// (must-fix 4): a cached copy whose stored `version` differs from the listed live version is
    /// crypto-shredded and treated as a miss — covering an in-place ciphertext mutation (a guardian
    /// re-blur, #458) the BlobID alone would not reveal.
    ///
    /// FAIL-LOUD on the shred: an expired/stale entry that cannot be fully shredded throws
    /// `StoreError.shredIncomplete` rather than returning stale bytes — never serve a copy we failed to
    /// drop.
    func read(_ blobID: BlobID, now: Date = Date(), liveVersion: Int? = nil) throws -> Data? {
        guard var record = try journal.loadOne(blobID) else { return nil }
        // TTL sweep: expired => shred + miss.
        if record.expiresAt <= now {
            try shred(blobID)
            return nil
        }
        // Version-fingerprint invalidation (must-fix 4): a re-blur supersede keeps the BlobID but bumps the
        // relay's per-blob `version`; a mismatch means the cached display copy is of a now-withdrawn child.
        if let liveVersion, liveVersion != record.version {
            try shred(blobID)
            return nil
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let jpeg = try BlobCrypto.open(try blobs.read(name: record.displayBlob), with: key)
        // Touch recency for LRU. Privacy-inert metadata inside the already-encrypted sidecar.
        record.lastReadAt = now
        try journal.upsert(record)
        return jpeg
    }

    /// Cheap read-only presence probe (ADR-0021 Slice 1 — backs incremental warming). Returns true iff a
    /// NON-EXPIRED sidecar exists for `blobID` whose stored `version` matches the supplied `version`. Unlike
    /// `read`, this NEVER shreds and NEVER mutates recency (`lastReadAt` is untouched), so a warm pass can ask
    /// "is this already cached at this version?" without disturbing the cache or paying a decrypt — it only
    /// decodes the sidecar via the journal. An absent / expired / version-mismatched / unopenable entry
    /// returns false (the warm pass then fetches that delta; a stale entry is left for the loud reconcile /
    /// TTL-on-read path to shred, not this probe).
    func has(_ blobID: BlobID, version: Int, now: Date = Date()) -> Bool {
        guard let record = try? journal.loadOne(blobID) else { return false }
        guard record.expiresAt > now else { return false }
        return record.version == version
    }

    /// AF44 — the presence probe the love/hide RETRY reads: does a sidecar RECORD exist for `blobID` at all
    /// (any version, ignoring TTL)? A grid heart/eye tap on a still whose display sidecar has not warmed yet
    /// throws `sidecarNotCached` (there is no record to attach the mark to); the model warms it via a decrypt and
    /// polls THIS to know the record has landed, then re-applies the write. Version/TTL-agnostic on purpose — the
    /// caller only needs "is there somewhere to write the mark now?", not a display-validity check. NEVER shreds,
    /// NEVER mutates recency. ON-DEVICE ONLY.
    func hasRecord(_ blobID: BlobID) -> Bool {
        (try? journal.loadOne(blobID)) != nil
    }

    // MARK: ViewTime (ADR-0022 — on-device-only attention duration)

    /// Read the persisted per-photo ViewTime (seconds) for `blobID`, or `0` on a miss / absent field. NEVER
    /// shreds and NEVER mutates recency — a pure metadata read the heatmap projects. ON-DEVICE ONLY: it only
    /// decodes the already-encrypted sidecar; nothing crosses a server boundary.
    func viewTime(_ blobID: BlobID) -> Double {
        (try? journal.loadOne(blobID))?.viewTime ?? 0
    }

    /// Every cached entry's `(blobID, viewTime)` — the heatmap's source of truth, projected onto the feed by
    /// the Spine. Entries the cache does not hold are simply absent (the Spine treats an absent photo as
    /// never-viewed / black). ON-DEVICE ONLY.
    func viewTimes() -> [BlobID: Double] {
        var out: [BlobID: Double] = [:]
        for record in (try? loadRecords()) ?? [] { out[record.blobID] = record.viewTime }
        return out
    }

    /// DEV-ONLY (Item 4): zero EVERY cached record's persisted ViewTime in place so the user can re-test the
    /// heatmap from black repeatedly. For each decodable sidecar, set `viewTime = 0` and re-seal via the SAME
    /// journal path `addViewTime` uses (no shred, no display-byte change, no version/expiry/recency change) —
    /// so a reset photo is byte-identical except its ViewTime field. Returns the count of records zeroed.
    /// ON-DEVICE ONLY: it re-seals sidecars in place; no server write, ever. Throws on a true I/O/crypto error
    /// (fail-loud) — a partial reset surfaces rather than silently leaving stale ViewTime.
    @discardableResult
    func resetAllViewTimes() throws -> Int {
        var zeroed = 0
        for var record in try loadRecords() where record.viewTime != 0 {
            record.viewTime = 0
            try journal.upsert(record)
            zeroed += 1
        }
        return zeroed
    }

    /// Zero ONE cached record's persisted ViewTime in place. Used when the user clears a filled heart: the
    /// photo returns to auto-love eligibility from an empty gauge, without writing an explicit un-heart.
    /// ON-DEVICE ONLY: same sidecar re-seal posture as `addViewTime`; no server write, ever.
    func resetViewTime(_ blobID: BlobID) throws {
        guard var record = try journal.loadOne(blobID) else { return }
        guard record.viewTime != 0 else { return }
        record.viewTime = 0
        try journal.upsert(record)
    }

    /// ADD `delta` seconds of ViewTime onto `blobID`'s persisted total — the periodic flush from the
    /// in-memory ViewTime accumulator (ADR-0022 §2.6). Idempotent-by-accumulation: each flush ADDS the
    /// seconds accrued since the last flush, never overwrites. A `delta <= 0` is a no-op. A blob with no
    /// cached sidecar yet (display not warmed) is SKIPPED — ViewTime rides the display-cache record's
    /// lifecycle, so there is nothing to attach it to until the photo is cached; the accrual for an
    /// uncached photo is simply dropped (it would have no record to be crypto-shredded with). Does NOT
    /// touch `lastReadAt` (ViewTime is not a display read) and does NOT alter expiry/version. ON-DEVICE
    /// ONLY: it re-seals the SAME sidecar in place; no server write, ever.
    func addViewTime(_ blobID: BlobID, delta: Double) throws {
        guard delta > 0 else { return }
        guard var record = try journal.loadOne(blobID) else { return }
        record.viewTime += delta
        try journal.upsert(record)
    }

    // MARK: Favourite / Heart (Heart Slice A — on-device-only display mark, mirrors ViewTime)

    /// Read the persisted per-photo FAVOURITE tri-state for `blobID`: `nil` = no explicit choice (auto), `true`
    /// = explicitly hearted, `false` = explicitly un-hearted. `nil` on a cache miss / absent field too. NEVER
    /// shreds and NEVER mutates recency — a pure metadata read, the SAME posture as `viewTime`. ON-DEVICE ONLY:
    /// it only decodes the already-encrypted sidecar; nothing crosses a server boundary, no receipts, never
    /// synced.
    func favourite(_ blobID: BlobID) -> Bool? {
        (try? journal.loadOne(blobID))?.favourite ?? nil
    }

    /// Every cached entry's `(blobID, favourite)` where an EXPLICIT choice exists — the heart filter's source of
    /// truth. Entries with no explicit choice (`favourite == nil`) are absent (the caller treats them as auto).
    /// ON-DEVICE ONLY.
    func favourites() -> [BlobID: Bool] {
        var out: [BlobID: Bool] = [:]
        for record in (try? loadRecords()) ?? [] {
            if let fav = record.favourite { out[record.blobID] = fav }
        }
        return out
    }

    /// SET the explicit favourite state for `blobID` — `true` (hearted), `false` (un-hearted), or `nil` (clear
    /// the explicit choice, back to auto). Re-seals the SAME sidecar in place via the journal (no shred, no
    /// display-byte change, no version/expiry/recency change) — byte-identical except this field, exactly the
    /// `addViewTime` re-seal posture. A blob with no cached sidecar yet is SKIPPED (the heart rides the
    /// display-cache record's lifecycle, like ViewTime, and is crypto-shredded WITH it). ON-DEVICE ONLY: never a
    /// server write, never synced, never a receipt. Fail-loud on a true I/O/crypto error.
    func setFavourite(_ blobID: BlobID, _ favourite: Bool?, requireCached: Bool = false) throws {
        guard var record = try journal.loadOne(blobID) else {
            if requireCached { throw StreamDisplayCacheStoreError.sidecarNotCached(blobID) }
            return
        }
        guard record.favourite != favourite else { return }
        record.favourite = favourite
        try journal.upsert(record)
    }

    // MARK: Hidden from stream (Row E — on-device-only display filter, mirrors the heart)

    /// Whether `blobID` is hidden from the user's stream timeline. False on a cache miss / absent field.
    func hiddenFromStream(_ blobID: BlobID) -> Bool {
        (try? journal.loadOne(blobID))?.hiddenFromStream ?? false
    }

    /// Every cached entry's id where `hiddenFromStream == true` — the hide filter's source of truth.
    func hiddenPhotoIDs() -> Set<BlobID> {
        var out = Set<BlobID>()
        for record in (try? loadRecords()) ?? [] where record.hiddenFromStream {
            out.insert(record.blobID)
        }
        return out
    }

    /// SET whether `blobID` is hidden from the stream timeline. Re-seals the sidecar in place (no shred). A blob
    /// with no cached sidecar yet is SKIPPED. ON-DEVICE ONLY.
    func setHiddenFromStream(_ blobID: BlobID, _ hidden: Bool, requireCached: Bool = false) throws {
        guard var record = try journal.loadOne(blobID) else {
            if requireCached { throw StreamDisplayCacheStoreError.sidecarNotCached(blobID) }
            return
        }
        guard record.hiddenFromStream != hidden else { return }
        record.hiddenFromStream = hidden
        try journal.upsert(record)
    }

    // MARK: Display aspect (true-aspect crop-relax — on-device-only layout hint, mirrors the heart)

    /// Read the persisted per-photo DISPLAY ASPECT (width / height) for `blobID`, or `nil` on a cache miss /
    /// absent field. NEVER shreds and NEVER mutates recency — a pure metadata read, the SAME posture as
    /// `favourite` / `viewTime`. ON-DEVICE ONLY: it only decodes the already-encrypted sidecar; the server
    /// NEVER sees photo dimensions (the aspect is not in StreamEntry, the relay, EXIF or XMP — only here).
    func displayAspect(_ blobID: BlobID) -> Double? {
        (try? journal.loadOne(blobID))?.displayAspect ?? nil
    }

    /// Every cached entry's `(blobID, displayAspect)` where an aspect has been recorded — the 1-up PEEK geometry's
    /// source of truth so a cached photo peeks true-aspect on the FIRST paint (no reflow), including across
    /// relaunch. The grid layout reads no aspect (hard 1:1 squares at every column count). Entries with no
    /// recorded aspect are absent (the caller falls back to 1:1). ON-DEVICE ONLY.
    func displayAspects() -> [BlobID: Double] {
        var out: [BlobID: Double] = [:]
        for record in (try? loadRecords()) ?? [] {
            if let aspect = record.displayAspect { out[record.blobID] = aspect }
        }
        return out
    }

    /// SET the recorded display aspect (width / height) for `blobID`. Re-seals the SAME sidecar in place via the
    /// journal (no shred, no display-byte change, no version/expiry/recency change) — byte-identical except this
    /// field, exactly the `addViewTime` / `setFavourite` re-seal posture. A blob with no cached sidecar yet is
    /// SKIPPED (the aspect rides the display-cache record's lifecycle, like the heart, and is crypto-shredded
    /// WITH it). A non-finite / non-positive aspect is ignored (a degenerate decode). ON-DEVICE ONLY: never a
    /// server write, never synced. Fail-loud on a true I/O/crypto error.
    func setDisplayAspect(_ blobID: BlobID, _ aspect: Double) throws {
        guard aspect.isFinite, aspect > 0 else { return }
        guard var record = try journal.loadOne(blobID) else { return }
        guard record.displayAspect != aspect else { return }
        record.displayAspect = aspect
        try journal.upsert(record)
    }

    // MARK: Write

    /// Cache a downsampled display JPEG for `blobID`. Blob FIRST, sidecar LAST (the sidecar is the commit
    /// marker — ADR-0008 §Atomicity). The effective expiry is `min(expiresAt ?? .distantFuture, cachedAt +
    /// cacheTTL)`. `version` is the relay's per-blob CAS version (must-fix 4), stored so a later listing's
    /// version mismatch invalidates the copy. Opportunistically enforces the size cap (must-fix 3) AFTER
    /// the write, evicting LRU entries through the crypto-shred path.
    ///
    /// CACHE POPULATION MAY be soft (must-fix 2): the CALLER decides whether to swallow a `store` error
    /// (display is non-load-bearing); this method itself fails loud on a true I/O/crypto error so the
    /// caller can choose. The SHRED done inside eviction is always loud.
    func store(blobID: BlobID, displayJPEG: Data, expiresAt: Date?, version: Int, now: Date = Date()) throws {
        let contentKey = SymmetricKey(size: .bits256)
        let displayName = "\(blobID).display.enc"
        // Blob first (commit-marker discipline): the sidecar below references it.
        try blobs.write(try BlobCrypto.seal(displayJPEG, with: contentKey), name: displayName)
        let effectiveExpiry = min(expiresAt ?? .distantFuture, now.addingTimeInterval(Self.cacheTTL))
        let record = DisplayCacheRecord(
            blobID: blobID,
            wrappedContentKey: try BlobCrypto.wrap(contentKey, under: storeKey),
            displayBlob: displayName,
            cachedAt: now,
            expiresAt: effectiveExpiry,
            lastReadAt: now,
            version: version)
        try journal.upsert(record)     // commit marker, written LAST
        // Size cap (must-fix 3) — opportunistic LRU eviction after the write so a hot store stays bounded.
        try enforceSizeCap()
    }

    /// Open the production display cache at `<ApplicationSupport>/displaycache` (same path/key as StreamHolder).
    /// Returns nil fail-soft when Application Support or the Keychain store key is unavailable.
    static func openDefault() -> StreamDisplayCacheStore? {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            let dir = base.appendingPathComponent("displaycache", isDirectory: true)
            let keyProvider: StoreKeyProviding = {
                #if targetEnvironment(simulator)
                if SimulatorDevStoreKeys.isActive {
                    return InMemoryStoreKeyProvider(key: SimulatorDevStoreKeys.displayCache)
                }
                #endif
                return KeychainStoreKeyProvider(service: "com.myclick.displaycache", account: "device-store-key")
            }()
            return try StreamDisplayCacheStore(directory: dir, keyProvider: keyProvider)
        } catch {
            return nil
        }
    }

    // MARK: Crypto-shred (KEY-FIRST — must-fix 2)

    /// Crypto-shred one cached entry. KEY-FIRST: delete the `.meta.enc` sidecar FIRST (it holds the only
    /// wrapped-key copy — once gone the display blob is unrecoverable), THEN the `.display.enc` blob.
    /// Verify-and-raise: if EITHER file survives, throw `StoreError.shredIncomplete([blobID])` (fail-loud,
    /// no silent fallbacks). Idempotent on an already-absent entry (a missing sidecar => the display name is
    /// recomputed by convention so an orphan blob is still swept).
    func shred(_ blobID: BlobID) throws {
        let record = try? journal.loadOne(blobID)
        let displayName = record?.displayBlob ?? "\(blobID).display.enc"
        // KEY-FIRST: drop the wrapped content key (the sidecar) before the blob — once the sidecar is gone
        // the blob is unrecoverable even if its own delete fails. We do NOT let a delete throw escape before
        // the verification: a failed delete must surface as `shredIncomplete` (the loud, semantically-precise
        // signal), not as a raw FileManager error — so attempt both deletes, then verify-and-raise.
        try? journal.remove(blobID)
        try? blobs.delete(name: displayName)
        // Verify both are gone — a survivor is a failed shred (recoverable bytes on disk).
        let metaURL = directory.appendingPathComponent("\(blobID)\(DisplayCacheJournal.sidecarSuffix)")
        let blobURL = directory.appendingPathComponent(displayName)
        if FileManager.default.fileExists(atPath: metaURL.path)
            || FileManager.default.fileExists(atPath: blobURL.path) {
            throw StoreError.shredIncomplete([blobID])
        }
    }

    // MARK: Receiver-side invalidation (must-fix 1) + launch reconcile

    /// RECEIVER-SIDE INVALIDATION — the PRIMARY retract/expiry path for a receiver (must-fix 1). Enumerate
    /// the CACHE (`allBlobIDs`) against the freshly-listed `liveBlobIDs` set, and crypto-shred every cached
    /// entry that is:
    ///   - NOT in the live set (retracted / superseded / TTL-expired off the relay — it vanished from the
    ///     listing), OR
    ///   - past its stored `expiresAt` (the local TTL sweep), OR
    ///   - version-stale vs the listed live version (must-fix 4 — a re-blur in place; pass `liveVersions`).
    ///
    /// We do NOT diff the in-memory `entries` (they are replaced wholesale on each reload, and a
    /// never-listed-this-session blob would be missed) — we enumerate the on-disk cache vs the live set.
    ///
    /// Also the LAUNCH reconcile: called once at app start (with whatever the first listing returns, or an
    /// empty live set before the first list to drop expired entries). It additionally sweeps:
    ///   - ORPHAN-KEY entries (should-fix): a sidecar that fails to OPEN under the current store key (a
    ///     fresh device / rotated key) is unrecoverable — crypto-shred-delete both files rather than throw
    ///     `journalCorrupt` and brick the feed. A new key => the whole directory is stale => safely swept.
    ///   - ORPHAN BLOBS: a `.display.enc` with no sidecar (a torn write) — deleted.
    ///
    /// FAIL-LOUD on shred (must-fix 2): a failed shred raises `StoreError.shredIncomplete` carrying EVERY
    /// id that could not be confirmed shredded — the caller logs it loudly and the entries are retried on
    /// the next reconcile (they were NOT reported as dropped). It does NOT abort the whole sweep on the
    /// first failure: it shreds everything it can, then raises with the survivors.
    /// `liveBlobIDs == nil` means "the live set is NOT known yet" — the LAUNCH reconcile, before the first
    /// feed list. In that case the absent-from-live shred is SKIPPED (only TTL + version + orphan sweeps
    /// run), because treating an unknown live set as "everything is absent" would crypto-shred the entire
    /// cache on every launch — the cold-relaunch re-download bug. Pass a real (possibly empty) Set ONLY
    /// when reconciling against a freshly-fetched listing (in `reload()`), where an empty set genuinely
    /// means "nothing is live, drop it all."
    func reconcile(liveBlobIDs: Set<BlobID>?, now: Date = Date(), liveVersions: [BlobID: Int] = [:]) throws {
        var unshreddable: [BlobID] = []

        // 1. Orphan-KEY sweep: drop entries whose sidecar won't open under the current store key.
        for blobID in sidecarBlobIDsOnDisk() {
            if !journal.canOpen(blobID) {
                // Unrecoverable under this key — delete both files directly (no key to "shred", the bytes
                // are already unreadable; we just reclaim disk). Treat a survivor as a failed sweep.
                deleteFilesDirectly(for: blobID)
            }
        }

        // 2. The live-set / TTL / version sweep over what remains decodable.
        for record in try loadRecords() {
            let blobID = record.blobID
            let expired = record.expiresAt <= now
            // A NIL live set (launch, before the first list) must NOT mark entries absent — that would nuke
            // the whole cache on every cold open. Only a KNOWN live set (from a real listing) shreds absentees.
            let absent = liveBlobIDs.map { !$0.contains(blobID) } ?? false
            let versionStale = liveVersions[blobID].map { $0 != record.version } ?? false
            if expired || absent || versionStale {
                do { try shred(blobID) }
                catch { unshreddable.append(blobID) }
            }
        }

        // 3. Orphan-BLOB sweep: any `.display.enc` referenced by no surviving sidecar (a torn write).
        let referenced = Set((try? loadRecords())?.map { $0.displayBlob } ?? [])
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".display.enc") && !referenced.contains(name) {
            try? blobs.delete(name: name)
        }

        if !unshreddable.isEmpty { throw StoreError.shredIncomplete(unshreddable) }
    }

    // MARK: Enumeration

    /// Every cached BlobID currently decodable under the store key (the live cache inventory). Orphan-key
    /// entries that won't open are EXCLUDED (they are unreadable; a reconcile sweeps them).
    func allBlobIDs() -> Set<BlobID> {
        Set(((try? loadRecords()) ?? []).map { $0.blobID })
    }

    // MARK: - Size cap + LRU eviction (must-fix 3)

    /// Enforce the size caps (must-fix 3 + ADR-0021 Slice 1). If EITHER the total on-disk size of the cached
    /// `.display.enc` blobs + their sidecars exceeds `byteCap`, OR the entry count exceeds `countCap`,
    /// crypto-shred the LEAST-recently-used entries (ordered by `lastReadAt`, then `cachedAt`) — through the
    /// SAME loud `shred` path, never a bare delete — until BOTH bounds are satisfied. Fail-loud: a failed
    /// eviction shred raises `shredIncomplete` (the entry stays and is retried).
    func enforceSizeCap(now: Date = Date()) throws {
        var total = directorySizeBytes()
        let records = (try? loadRecords()) ?? []
        var count = records.count
        guard total > byteCap || count > countCap else { return }
        // Oldest-first by recency: lastReadAt ascending, then cachedAt ascending.
        let lru = records.sorted {
            ($0.lastReadAt, $0.cachedAt) < ($1.lastReadAt, $1.cachedAt)
        }
        var unshreddable: [BlobID] = []
        for record in lru {
            // Stop once BOTH the byte total and the entry count fit.
            guard total > byteCap || count > countCap else { break }
            let entrySize = sizeOf(name: record.displayBlob)
                + sizeOf(name: "\(record.blobID)\(DisplayCacheJournal.sidecarSuffix)")
            do {
                try shred(record.blobID)
                total -= entrySize
                count -= 1
            } catch {
                unshreddable.append(record.blobID)
            }
        }
        if !unshreddable.isEmpty { throw StoreError.shredIncomplete(unshreddable) }
    }

    // MARK: - Private helpers

    private func loadRecords() throws -> [DisplayCacheRecord] { try journal.load() }

    /// The `BlobID`s of every `.meta.enc` sidecar physically present (regardless of whether it opens) — the
    /// orphan-key sweep enumerates these and tests `canOpen`.
    private func sidecarBlobIDsOnDisk() -> [BlobID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(DisplayCacheJournal.sidecarSuffix) else { return nil }
            let idPart = String(name.dropLast(DisplayCacheJournal.sidecarSuffix.count))
            return UUID(uuidString: idPart)
        }
    }

    /// Delete both files for an unrecoverable (orphan-key) entry directly — there is no key to shred (the
    /// bytes are already unreadable under the current store key); this just reclaims disk.
    private func deleteFilesDirectly(for blobID: BlobID) {
        try? blobs.delete(name: "\(blobID).display.enc")
        try? FileManager.default.removeItem(
            at: directory.appendingPathComponent("\(blobID)\(DisplayCacheJournal.sidecarSuffix)"))
    }

    private func directorySizeBytes() -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".enc") }.reduce(0) { $0 + sizeOf(name: $1) }
    }

    private func sizeOf(name: String) -> Int {
        let url = directory.appendingPathComponent(name)
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? Int) ?? 0
    }
}

// MARK: - DisplayCacheRecord — one cached entry's sidecar contents
//
// Schema-identical pattern to `PocketRecord`: the wrapped per-file content key, the display blob ref, and
// the cache-control metadata (TTL + LRU recency + the version fingerprint). Deleting the record is the
// crypto-shred (the wrapped key is gone, the display blob is unrecoverable). All fields are privacy-inert
// cache metadata that ride INSIDE the already-encrypted sidecar; nothing crosses a server boundary.
struct DisplayCacheRecord: Codable, Equatable {
    let blobID: BlobID
    let wrappedContentKey: Data
    let displayBlob: String
    let cachedAt: Date
    var expiresAt: Date
    /// LRU recency — updated on every read; the size-cap eviction orders by this (then `cachedAt`).
    var lastReadAt: Date
    /// The relay's per-blob CAS `version` (must-fix 4 — `StreamBlob.version` / `StreamEntry.version`), the
    /// version FINGERPRINT. A re-blur supersede keeps the BlobID but the listing's version differs, so a
    /// mismatch on read/reconcile invalidates the cached copy.
    var version: Int
    /// ViewTime (ADR-0022 / data-model.md on-device-store section) — the per-photo ATTENTION duration in
    /// SECONDS this viewer has spent looking at this photo, accrued by the area-weighted ViewTime sampler.
    /// ON-DEVICE ONLY: it rides INSIDE the already-encrypted sidecar, is server-invisible BY CONSTRUCTION,
    /// is NEVER synced (no RPC, no upload, no aggregate) and is NEVER written into a developed photo's
    /// EXIF/XMP (the provenance stamp stays identity-free AND ViewTime-free). It shares this record's
    /// lifecycle and is crypto-shredded WITH the record on retract / expiry / eviction (deleting the
    /// sidecar drops it). Default 0 so an older sidecar written before this field decodes as never-viewed.
    var viewTime: Double = 0
    /// FAVOURITE / HEART (Heart Slice A) — the on-device-only per-photo heart TRI-STATE: `nil` = no explicit
    /// choice (auto: the effective heart falls back to "ViewTime >= keep threshold"), `true` = explicitly
    /// hearted, `false` = explicitly un-hearted (overrides an auto-full). Same privacy posture as `viewTime`:
    /// it rides INSIDE the already-encrypted sidecar, is server-invisible BY CONSTRUCTION, is NEVER synced (no
    /// RPC, no upload, no receipt — "X hearted your photo" is forbidden, exactly as seen/viewTime), is NEVER
    /// written into a developed photo's EXIF/XMP, shares this record's lifecycle and is crypto-shredded WITH
    /// the record. Default `nil` so an older sidecar written before this field decodes as "no explicit choice".
    var favourite: Bool? = nil
    /// HIDDEN FROM STREAM (Row E) — when true the photo is omitted from the user's timeline unless "show hidden"
    /// is on (then it renders dimmed). NOT deleted from the relay — a pure on-device display filter, same privacy
    /// posture as `favourite` / `viewTime`: rides inside the encrypted sidecar, server-invisible, never synced,
    /// never written to EXIF/XMP, crypto-shredded WITH the record. Default false ⇒ visible.
    var hiddenFromStream: Bool = false
    /// DISPLAY ASPECT (true-aspect crop-relax) — the photo's `width / height`, computed from the decrypted
    /// display image's size on the FIRST decrypt (when the photo first streams into the cache) and persisted
    /// here so the masonry layout (<=2 columns) paints the photo's real shape on the FIRST frame — including
    /// across relaunch, after `warmEntireFeed`, with NO reflow. Same privacy posture as `viewTime` / `favourite`:
    /// it rides INSIDE the already-encrypted sidecar, is server-invisible BY CONSTRUCTION (the aspect is NOT in
    /// `StreamEntry`, the relay, EXIF or XMP — the server NEVER sees photo dimensions), is NEVER synced, shares
    /// this record's lifecycle and is crypto-shredded WITH the record. Default `nil` so an older sidecar written
    /// before this field decodes as "aspect not yet known" (the layout falls back to 1:1 until the next decrypt
    /// records it).
    var displayAspect: Double? = nil

    private enum CodingKeys: String, CodingKey {
        case blobID, wrappedContentKey, displayBlob, cachedAt, expiresAt, lastReadAt, version
        case viewTime, favourite, hiddenFromStream, displayAspect
    }

    init(blobID: BlobID, wrappedContentKey: Data, displayBlob: String, cachedAt: Date,
         expiresAt: Date, lastReadAt: Date, version: Int,
         viewTime: Double = 0, favourite: Bool? = nil, hiddenFromStream: Bool = false,
         displayAspect: Double? = nil) {
        self.blobID = blobID
        self.wrappedContentKey = wrappedContentKey
        self.displayBlob = displayBlob
        self.cachedAt = cachedAt
        self.expiresAt = expiresAt
        self.lastReadAt = lastReadAt
        self.version = version
        self.viewTime = viewTime
        self.favourite = favourite
        self.hiddenFromStream = hiddenFromStream
        self.displayAspect = displayAspect
    }

    /// EXPLICIT decoder so the ADDITIVE on-device fields (`viewTime`, `favourite`, `hiddenFromStream`,
    /// `displayAspect`) fall back to their defaults when a sidecar written by an OLDER app version omits
    /// them — the documented backward-compat contract for each field above. The Swift 5 synthesized
    /// decoder does NOT honour a stored-property default for a MISSING key here (it throws `keyNotFound`),
    /// which would make every pre-existing on-disk sidecar undecodable — silently losing ViewTime / heart /
    /// hidden / aspect and (in the throwing load paths) raising `journalCorrupt`. `decodeIfPresent ?? default`
    /// restores forward-compatible decoding without changing the on-disk format (the encoder still writes
    /// every field).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blobID = try c.decode(BlobID.self, forKey: .blobID)
        wrappedContentKey = try c.decode(Data.self, forKey: .wrappedContentKey)
        displayBlob = try c.decode(String.self, forKey: .displayBlob)
        cachedAt = try c.decode(Date.self, forKey: .cachedAt)
        expiresAt = try c.decode(Date.self, forKey: .expiresAt)
        lastReadAt = try c.decode(Date.self, forKey: .lastReadAt)
        version = try c.decode(Int.self, forKey: .version)
        viewTime = try c.decodeIfPresent(Double.self, forKey: .viewTime) ?? 0
        favourite = try c.decodeIfPresent(Bool.self, forKey: .favourite)
        hiddenFromStream = try c.decodeIfPresent(Bool.self, forKey: .hiddenFromStream) ?? false
        displayAspect = try c.decodeIfPresent(Double.self, forKey: .displayAspect)
    }
}

// MARK: - DisplayCacheJournal — one sealed sidecar per cached entry (modelled on PocketJournal / ADR-0008)
//
// `<blobid>.meta.enc`, whole-file AES-256-GCM under the device CACHE store key (the SAME `BlobCrypto`
// sealing the pocket's sidecars — no new key material, no key-hierarchy change). The sidecar content is
// exactly one `DisplayCacheRecord`. The sidecar is the COMMIT MARKER (blob first, sidecar last); crypto-
// shred is "delete the sidecar, then the blob" (the store does both, key-first).
struct DisplayCacheJournal {
    let directory: URL
    let storeKey: SymmetricKey

    /// The sidecar suffix. A `*.meta.enc` file is a metadata sidecar; a `*.display.enc` is a blob. (The
    /// suffix matches the pocket's so the same blob/sidecar discrimination reads the same.)
    static let sidecarSuffix = ".meta.enc"

    private func sidecarURL(_ blobID: BlobID) -> URL {
        directory.appendingPathComponent("\(blobID)\(Self.sidecarSuffix)")
    }

    /// Every decodable record: enumerate `*.meta.enc`, decrypt + decode each. A sidecar that fails to OPEN
    /// under the current store key (orphan-key, e.g. a fresh device) is SKIPPED here (the store's reconcile
    /// sweeps it) rather than throwing — so a single stale sidecar can never brick the whole feed. A sidecar
    /// that opens but fails to DECODE (true corruption) throws `journalCorrupt` (loud).
    func load() throws -> [DisplayCacheRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var records: [DisplayCacheRecord] = []
        for name in names where name.hasSuffix(Self.sidecarSuffix) {
            let ciphertext = try Data(contentsOf: directory.appendingPathComponent(name))
            // Wrong-key (orphan-key) => skip; the reconcile orphan-key sweep drops it. Decode failure on a
            // SUCCESSFULLY-OPENED payload => loud corruption.
            guard let plaintext = try? BlobCrypto.open(ciphertext, with: storeKey) else { continue }
            do { records.append(try JSONDecoder().decode(DisplayCacheRecord.self, from: plaintext)) }
            catch { throw StoreError.journalCorrupt }
        }
        return records
    }

    /// One record by BlobID (O(1)). Returns nil if the sidecar is absent (a miss / shredded). Throws
    /// `journalCorrupt` only on a successfully-opened-but-undecodable payload; an orphan-key sidecar that
    /// won't open returns nil (the reconcile sweeps it).
    func loadOne(_ blobID: BlobID) throws -> DisplayCacheRecord? {
        let url = sidecarURL(blobID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let plaintext = try? BlobCrypto.open(try Data(contentsOf: url), with: storeKey) else { return nil }
        do { return try JSONDecoder().decode(DisplayCacheRecord.self, from: plaintext) }
        catch { throw StoreError.journalCorrupt }
    }

    /// Whether `<blobID>.meta.enc` exists AND OPENS under the current store key (the orphan-key test). A
    /// present-but-unopenable sidecar (wrong key) returns false; the store deletes both files.
    func canOpen(_ blobID: BlobID) -> Bool {
        let url = sidecarURL(blobID)
        guard let data = try? Data(contentsOf: url) else { return false }
        return (try? BlobCrypto.open(data, with: storeKey)) != nil
    }

    /// Write ONLY `<blobID>.meta.enc` (O(1)), atomically (temp-write + rename), with
    /// `NSFileProtectionComplete` + `isExcludedFromBackup` — identical security posture to the pocket's
    /// sidecar `upsert`.
    func upsert(_ record: DisplayCacheRecord) throws {
        let plaintext = try JSONEncoder().encode(record)
        let ciphertext = try BlobCrypto.seal(plaintext, with: storeKey)
        var url = sidecarURL(record.blobID)
        try ciphertext.write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    /// Delete `<blobID>.meta.enc` (the key-first half of the crypto-shred). Idempotent on an absent file.
    func remove(_ blobID: BlobID) throws {
        let url = sidecarURL(blobID)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
