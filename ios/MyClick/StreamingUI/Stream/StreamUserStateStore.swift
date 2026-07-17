import Foundation
import CryptoKit

// MARK: - StreamUserStateStore — the durable on-device USER-STATE store for the Stream feed (PROTOCOL.md §8.22)
//
// A receiver marks the photos in their feed: a LOVE, a HIDE, and the DWELL seconds the attention heatmap is
// drawn from. These are USER STATE — the viewer authored them and nothing in the media bytes can reconstruct
// them. That property rules out the §8.10 display cache (`StreamDisplayCacheStore`), which evicts under a cap,
// sweeps on a TTL, and calls a miss NORMAL — a structure licensed to delete would eventually delete a love
// while the publication is still live on the relay. So user state gets its OWN store, with a lifetime tied to
// the PUBLICATION rather than to any local copy of its bytes.
//
// POSTURE (§8.22 — the same §8.8 machinery as the display cache, with one new SHAPE):
//   - Directory `<ApplicationSupport>/streamuserstate` — a SIBLING of the display cache, Application Support
//     (NOT Caches).
//   - SIDECAR-ONLY, no blob: one sealed `<publicationid>.userstate.enc` per marked publication is the ENTIRE
//     item, so §8.8's blob-first/sidecar-last commit rule degenerates to a single atomic write, and shred is
//     the deletion of that one file. AES-256-GCM under the device user-state key, `NSFileProtectionComplete`,
//     excluded from backup, committed by atomic rename.
//   - ITS OWN device key, a DISTINCT Keychain service (`com.myclick.streamuserstate`). §8.10 gives its cache a
//     distinct key so the cache can be DROPPED; this store's key is distinct for the OPPOSITE reason — so that
//     dropping the cache (a wipe, a sweep, a re-warm of the feed) CANNOT take the viewer's marks with it.
//   - KEYED BY THE PUBLICATION id (`StreamEntry.id` / `BlobID`), NOT by publication-and-version: a re-blur
//     bumps the relay's CAS version and invalidates the cached bytes, but it does not change whose photo it is
//     or whether the viewer loved it, so the mark survives the re-blur.
//   - MINTED ON DEMAND for any publication in the feed: "there is no record to attach this mark to" — a state
//     the display cache genuinely can be in — is NOT a state this store can be in. A write persists or it
//     THROWS; it MUST NOT return quietly having done nothing (a caller flushing an accumulator reads a quiet
//     return as success and drains what it flushed — a silent no-op destroys the dwell). The mirror-image error
//     of gating the write on a "cached" precondition and relaxing the gate when it fires is forbidden too:
//     THERE IS NO `requireCached` here — a write always lands.
//   - NO SIZE CAP, NO EVICTION: a record is a few tens of bytes and dies with its publication.
//   - ITS OWN RECONCILE: shred on the PUBLICATION'S death only — absent from a TRUSTWORTHY live listing OR past
//     the publication's own unfolded `root_expires_at`. A LOCAL-copy drop (cache LRU/TTL/re-blur/wipe) never
//     touches a mark. Absent-shred runs only against a trustworthy listing (both listings succeeded AND their
//     union is non-empty); a nil live set (launch, before the first list) sweeps expiry only.
//
// ON-DEVICE ONLY: the store crosses no device boundary — no server data-flow, no ledger, no receipt, no
// aggregate, and nothing written into a developed photo's provenance stamp. Per-device by design: the key is
// never escrowed and the sidecars are excluded from backup, so a replaced/restored phone starts with no marks
// ("your loves, hides, and dwell live on the phone that made them").
//
// NOTE the display ASPECT deliberately does NOT live here — it is a DISPLAY DERIVATION the bytes author (a
// decrypt recovers it), so it stays a §8.10 display-cache entry's business (`DisplayCacheRecord.displayAspect`).
@MainActor
final class StreamUserStateStore {
    private let journal: StreamUserStateJournal
    private let directory: URL

    init(directory: URL, keyProvider: StoreKeyProviding) throws {
        self.directory = directory
        // The store IS its own directory: create it up front so the first sidecar write lands.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.journal = StreamUserStateJournal(directory: directory, storeKey: try keyProvider.storeKey())
    }

    // MARK: Favourite / Heart (tri-state)

    /// The persisted per-photo FAVOURITE tri-state: `nil` = no explicit choice (auto), `true` = explicitly
    /// hearted, `false` = explicitly un-hearted. `nil` on an absent record too.
    func favourite(_ id: BlobID) -> Bool? {
        (try? journal.loadOne(id))?.favourite ?? nil
    }

    /// Every marked publication's `(id, favourite)` where an EXPLICIT choice exists — the heart filter's source.
    func favourites() -> [BlobID: Bool] {
        var out: [BlobID: Bool] = [:]
        for record in (try? journal.load()) ?? [] {
            if let fav = record.favourite { out[record.publicationID] = fav }
        }
        return out
    }

    /// U1 — the more-informative of two `root_expires_at` values. A REAL relay expiry (anything but the
    /// `.distantFuture` defensive sentinel) beats an unknown, so a feed-driven UPDATE refreshes a defensively-
    /// minted `.distantFuture` up to the real expiry, while a later launch-time defensive write (which passes
    /// `.distantFuture`) never clobbers an already-good expiry back to unknown. Applied on every mint AND update
    /// so the record's `rootExpiresAt` monotonically improves toward the true relay value.
    private static func moreInformativeExpiry(existing: Date, incoming: Date) -> Date {
        incoming == .distantFuture ? existing : incoming
    }

    /// SET the explicit favourite state — `true`, `false`, or `nil` (clear, back to auto). MINTS the record on
    /// demand (§8.22: a write always has somewhere to land). Clearing (`nil`) on a publication with no record is
    /// a genuine idempotent no-op — absence already IS "no explicit choice" — never a lost write. Fail-loud on a
    /// true I/O/crypto error. ON-DEVICE ONLY.
    func setFavourite(_ id: BlobID, _ favourite: Bool?, rootExpiresAt: Date = .distantFuture) throws {
        let existing = try journal.loadOne(id)
        if favourite == nil, existing == nil { return }   // desired state (auto) already met by absence
        guard existing?.favourite != favourite || existing == nil else { return }
        var record = existing ?? StreamUserStateRecord(publicationID: id, rootExpiresAt: rootExpiresAt)
        record.rootExpiresAt = Self.moreInformativeExpiry(existing: record.rootExpiresAt, incoming: rootExpiresAt)
        record.favourite = favourite
        try journal.upsert(record)
    }

    // MARK: Hidden from stream

    /// Whether `id` is hidden from the user's timeline. False on an absent record.
    func hiddenFromStream(_ id: BlobID) -> Bool {
        (try? journal.loadOne(id))?.hiddenFromStream ?? false
    }

    /// Every marked publication's id where `hiddenFromStream == true` — the hide filter's source.
    func hiddenPhotoIDs() -> Set<BlobID> {
        var out = Set<BlobID>()
        for record in (try? journal.load()) ?? [] where record.hiddenFromStream {
            out.insert(record.publicationID)
        }
        return out
    }

    /// SET whether `id` is hidden from the timeline. MINTS on demand. Setting `false` on a publication with no
    /// record is a genuine idempotent no-op (absence already IS visible). Fail-loud. ON-DEVICE ONLY.
    func setHiddenFromStream(_ id: BlobID, _ hidden: Bool, rootExpiresAt: Date = .distantFuture) throws {
        let existing = try journal.loadOne(id)
        if hidden == false, existing == nil { return }   // desired state (visible) already met by absence
        guard existing?.hiddenFromStream != hidden || existing == nil else { return }
        var record = existing ?? StreamUserStateRecord(publicationID: id, rootExpiresAt: rootExpiresAt)
        record.rootExpiresAt = Self.moreInformativeExpiry(existing: record.rootExpiresAt, incoming: rootExpiresAt)
        record.hiddenFromStream = hidden
        try journal.upsert(record)
    }

    // MARK: ViewTime (dwell seconds)

    /// The persisted per-photo dwell seconds, or `0` on an absent record.
    func viewTime(_ id: BlobID) -> Double {
        (try? journal.loadOne(id))?.viewTime ?? 0
    }

    /// Every marked publication's `(id, viewTime)` — the heatmap's source of truth. A publication with no record
    /// is absent (the Spine treats an absent photo as never-viewed).
    func viewTimes() -> [BlobID: Double] {
        var out: [BlobID: Double] = [:]
        for record in (try? journal.load()) ?? [] { out[record.publicationID] = record.viewTime }
        return out
    }

    /// ADD `delta` seconds onto `id`'s persisted dwell total — the periodic flush from the in-memory ViewTime
    /// accumulator. Idempotent-by-accumulation (each flush ADDS, never overwrites). A `delta <= 0` is a no-op.
    /// MINTS the record on demand (§8.22: unlike the old display-cache path, an uncached photo is NEVER skipped
    /// — a video, a Live Photo, or a still whose display copy has not warmed all get a record). Fail-loud so a
    /// real persist failure surfaces to the flush caller rather than draining the accumulator on a silent no-op.
    /// ON-DEVICE ONLY.
    func addViewTime(_ id: BlobID, delta: Double, rootExpiresAt: Date = .distantFuture) throws {
        guard delta > 0 else { return }
        var record = try journal.loadOne(id) ?? StreamUserStateRecord(publicationID: id, rootExpiresAt: rootExpiresAt)
        record.rootExpiresAt = Self.moreInformativeExpiry(existing: record.rootExpiresAt, incoming: rootExpiresAt)
        record.viewTime += delta
        try journal.upsert(record)
    }

    /// Zero ONE publication's dwell in place (a cleared filled heart returns to auto-love from an empty gauge).
    /// No mint — an absent record already reads 0. ON-DEVICE ONLY.
    func resetViewTime(_ id: BlobID) throws {
        guard var record = try journal.loadOne(id), record.viewTime != 0 else { return }
        record.viewTime = 0
        try journal.upsert(record)
    }

    /// DEV-ONLY: zero EVERY record's dwell in place (re-test the heatmap from black). Returns the count zeroed.
    /// Fail-loud on a true I/O/crypto error. ON-DEVICE ONLY.
    @discardableResult
    func resetAllViewTimes() throws -> Int {
        var zeroed = 0
        for var record in try journal.load() where record.viewTime != 0 {
            record.viewTime = 0
            try journal.upsert(record)
            zeroed += 1
        }
        return zeroed
    }

    // MARK: Crypto-shred (sidecar-only — the whole item is one file)

    /// Crypto-shred one record: delete the sidecar (the ENTIRE item — no blob) and verify it is gone. A survivor
    /// is a failed shred: throw `StoreError.shredIncomplete([id])` (fail-loud, no silent fallbacks). Idempotent
    /// on an already-absent record.
    func shred(_ id: BlobID) throws {
        try? journal.remove(id)
        if FileManager.default.fileExists(atPath: journal.sidecarURL(id).path) {
            throw StoreError.shredIncomplete([id])
        }
    }

    // MARK: Reconcile — the PUBLICATION'S death, never the copy's (§8.22)

    /// Shred every record whose PUBLICATION is gone: absent from a TRUSTWORTHY live listing OR past its own
    /// unfolded `rootExpiresAt`. NEVER shreds for a merely-local-copy drop (that is the display cache's business).
    ///
    /// `livePublicationIDs == nil` means the live set is NOT known yet — the LAUNCH reconcile, before the first
    /// feed list. Absent-shred is SKIPPED then (only the expiry sweep runs), because treating an unknown live set
    /// as "everything is absent" would erase every mark on every launch. Pass a real (possibly empty) Set ONLY
    /// against a freshly-fetched, trustworthy listing — the caller enforces "both listings succeeded AND union
    /// non-empty" exactly as the display-cache reconcile does.
    ///
    /// FAIL-LOUD: a failed shred is aggregated and raised as `shredIncomplete` carrying every id that could not
    /// be confirmed shredded (retried on the next reconcile); it does NOT abort the whole sweep on the first
    /// failure.
    func reconcile(livePublicationIDs: Set<BlobID>?, now: Date = Date()) throws {
        var unshreddable: [BlobID] = []
        for record in (try? journal.load()) ?? [] {
            let id = record.publicationID
            let expired = record.rootExpiresAt <= now
            let absent = livePublicationIDs.map { !$0.contains(id) } ?? false
            if expired || absent {
                do { try shred(id) } catch { unshreddable.append(id) }
            }
        }
        // Orphan-key sweep: a sidecar that won't OPEN under the current store key (a fresh device / rotated key)
        // is unrecoverable — delete it directly to reclaim disk rather than brick the feed.
        for id in journal.sidecarIDsOnDisk() where !journal.canOpen(id) {
            try? FileManager.default.removeItem(at: journal.sidecarURL(id))
        }
        if !unshreddable.isEmpty { throw StoreError.shredIncomplete(unshreddable) }
    }

    /// Every publication id with a decodable record under the store key.
    func allPublicationIDs() -> Set<BlobID> {
        Set(((try? journal.load()) ?? []).map { $0.publicationID })
    }

    // MARK: Open the production store

    /// Open the production user-state store at `<ApplicationSupport>/streamuserstate` (distinct Keychain service
    /// from the display cache's). Returns nil ONLY when Application Support or the Keychain store key is genuinely
    /// unavailable — the caller then renders the love/hide controls INERT (they do not accept a tap they cannot
    /// honour), never a tappable control that silently loses the mark.
    static func openDefault() -> StreamUserStateStore? {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            let dir = base.appendingPathComponent("streamuserstate", isDirectory: true)
            let keyProvider: StoreKeyProviding = {
                #if targetEnvironment(simulator)
                if SimulatorDevStoreKeys.isActive {
                    return InMemoryStoreKeyProvider(key: SimulatorDevStoreKeys.streamUserState)
                }
                #endif
                return KeychainStoreKeyProvider(service: "com.myclick.streamuserstate", account: "device-store-key")
            }()
            return try StreamUserStateStore(directory: dir, keyProvider: keyProvider)
        } catch {
            return nil
        }
    }
}

// MARK: - StreamUserStateRecord — one marked publication's sidecar contents
//
// Per publication: the love tri-state, the hide flag, the accumulated dwell seconds, and the publication's own
// unfolded `root_expires_at` (the reconcile shreds on THIS alone — NOT the display cache's folded
// min(relay, cachedAt+TTL), which cannot answer "did the publication expire or did my copy go stale?"). All
// fields are privacy-inert behavioural marks that ride INSIDE the already-encrypted sidecar; nothing crosses a
// server boundary. Deleting the sidecar IS the crypto-shred.
struct StreamUserStateRecord: Codable, Equatable {
    let publicationID: BlobID
    /// LOVE tri-state: `nil` = auto (effective heart falls back to dwell >= keep threshold), `true` = explicitly
    /// hearted, `false` = explicitly un-hearted.
    var favourite: Bool?
    /// HIDE from the timeline. A pure on-device display filter — NOT a relay delete.
    var hiddenFromStream: Bool
    /// Accumulated dwell SECONDS this viewer has spent on the photo (the attention heatmap's number).
    var viewTime: Double
    /// The PUBLICATION'S own unfolded `root_expires_at` — the reconcile's expiry backstop (§8.22). `.distantFuture`
    /// when the minting caller did not know it (a launch-time mint), refreshed to the real relay expiry whenever
    /// a feed-driven write mints or updates the record.
    var rootExpiresAt: Date

    init(publicationID: BlobID, favourite: Bool? = nil, hiddenFromStream: Bool = false,
         viewTime: Double = 0, rootExpiresAt: Date = .distantFuture) {
        self.publicationID = publicationID
        self.favourite = favourite
        self.hiddenFromStream = hiddenFromStream
        self.viewTime = viewTime
        self.rootExpiresAt = rootExpiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case publicationID, favourite, hiddenFromStream, viewTime, rootExpiresAt
    }

    /// EXPLICIT decoder so a sidecar written by an older build (or one that omits an additive field) decodes to
    /// the documented default rather than throwing `keyNotFound`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        publicationID = try c.decode(BlobID.self, forKey: .publicationID)
        favourite = try c.decodeIfPresent(Bool.self, forKey: .favourite)
        hiddenFromStream = try c.decodeIfPresent(Bool.self, forKey: .hiddenFromStream) ?? false
        viewTime = try c.decodeIfPresent(Double.self, forKey: .viewTime) ?? 0
        rootExpiresAt = try c.decodeIfPresent(Date.self, forKey: .rootExpiresAt) ?? .distantFuture
    }
}

// MARK: - StreamUserStateJournal — one sealed sidecar per marked publication (sidecar-only, no blob)
//
// `<publicationid>.userstate.enc`, whole-file AES-256-GCM under the device user-state store key (the SAME
// `BlobCrypto` sealing the pocket / display-cache sidecars — no new key material, no key-hierarchy change). The
// sidecar content is exactly one `StreamUserStateRecord`, and it is the WHOLE item: there is no blob, so the
// commit is a single atomic write and the shred is the deletion of this one file.
struct StreamUserStateJournal {
    let directory: URL
    let storeKey: SymmetricKey

    static let sidecarSuffix = ".userstate.enc"

    func sidecarURL(_ id: BlobID) -> URL {
        directory.appendingPathComponent("\(id)\(Self.sidecarSuffix)")
    }

    /// Every decodable record. A sidecar that fails to OPEN under the current store key (orphan-key) is SKIPPED
    /// (the store's reconcile sweeps it); U2 — a sidecar that OPENS but fails to DECODE (one corrupt record) is
    /// likewise SKIPPED rather than throwing, so a single bad record can no longer blank the WHOLE set (which had
    /// made every mark read empty and made reconcile shred nothing). The reconcile sweeps the isolated bad file;
    /// the rest of the records load normally.
    func load() throws -> [StreamUserStateRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var records: [StreamUserStateRecord] = []
        for name in names where name.hasSuffix(Self.sidecarSuffix) {
            let ciphertext = try Data(contentsOf: directory.appendingPathComponent(name))
            guard let plaintext = try? BlobCrypto.open(ciphertext, with: storeKey) else { continue }
            guard let record = try? JSONDecoder().decode(StreamUserStateRecord.self, from: plaintext) else { continue }
            records.append(record)
        }
        return records
    }

    /// One record by publication id. nil if the sidecar is absent (a miss) or won't open (orphan-key).
    func loadOne(_ id: BlobID) throws -> StreamUserStateRecord? {
        let url = sidecarURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let plaintext = try? BlobCrypto.open(try Data(contentsOf: url), with: storeKey) else { return nil }
        do { return try JSONDecoder().decode(StreamUserStateRecord.self, from: plaintext) }
        catch { throw StoreError.journalCorrupt }
    }

    /// Whether `<id>.userstate.enc` exists AND opens under the current store key (the orphan-key test).
    func canOpen(_ id: BlobID) -> Bool {
        guard let data = try? Data(contentsOf: sidecarURL(id)) else { return false }
        return (try? BlobCrypto.open(data, with: storeKey)) != nil
    }

    /// The publication ids of every `*.userstate.enc` sidecar physically present.
    func sidecarIDsOnDisk() -> [BlobID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(Self.sidecarSuffix) else { return nil }
            return UUID(uuidString: String(name.dropLast(Self.sidecarSuffix.count)))
        }
    }

    /// Write ONLY `<id>.userstate.enc`, atomically, `NSFileProtectionComplete` + backup-excluded — identical
    /// security posture to the pocket / display-cache sidecar `upsert`.
    func upsert(_ record: StreamUserStateRecord) throws {
        let plaintext = try JSONEncoder().encode(record)
        let ciphertext = try BlobCrypto.seal(plaintext, with: storeKey)
        var url = sidecarURL(record.publicationID)
        try ciphertext.write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    /// Delete `<id>.userstate.enc` (the whole crypto-shred). Idempotent on an absent file.
    func remove(_ id: BlobID) throws {
        let url = sidecarURL(id)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
