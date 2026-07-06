// MyClick/Store/CaptureSidecarStore.swift
import Foundation
import CryptoKit
import CoreGraphics
import os

/// The encrypted face-crop sidecar store's seam (ADR-0007; normative form PROTOCOL.md §4.8). One
/// protocol so the roster store (shred + launch reconciliation), the enrolment/correction write paths
/// (put), and the owner's gallery UI (loadImage) share a single store — and so tests can observe the
/// shred lifecycle with a fake.
/// One decrypted sidecar, as the gallery and the re-embedding seam consume it: the stored image —
/// since the b2 wave the SUBJECT-MASKED CONTEXT CROP — plus the pixel rect of the tight aligned
/// matcher crop within it. `matcherRect` is nil for a legacy tight-crop sidecar (pre-b2), which
/// remains valid: the whole image IS the matcher crop, rendered full-bleed with no marker.
struct SidecarImage {
    let image: CGImage
    let matcherRect: CGRect?
}

protocol CaptureSidecarStoring {
    /// Persist one capture's sidecar JPEG — the subject-masked context crop, or the bare aligned
    /// matcher crop as the §4.8 fallback — keyed 1:1 by the capture's id. `matcherRect` locates the
    /// tight aligned matcher crop within the stored image (its own pixel coords, top-left origin);
    /// nil means the stored image IS the bare matcher crop (the legacy form). The bytes are sealed
    /// under a fresh per-file content key (wrapped by the device store key) before they touch disk;
    /// the caller zeroes its plaintext buffer after this returns. Re-putting the same id replaces.
    func put(_ jpegData: Data, forCaptureID id: UUID, matcherRect: CGRect?) throws
    /// Decrypt one sidecar for ON-SCREEN DISPLAY TO THE CAPTURE'S OWNER in the roster/enrolment UI —
    /// decrypt-use (a) of exactly two named in PROTOCOL §4.8. The decoded image lives in memory only;
    /// views release it when they disappear.
    func loadSidecar(forCaptureID id: UUID) throws -> SidecarImage
    /// Whether a sidecar exists for this capture id (drives the gallery's crop-vs-dashed-placeholder
    /// affordance without decrypting anything).
    func hasSidecar(forCaptureID id: UUID) -> Bool
    /// Crypto-shred the sidecars for these capture ids: destroy each wrapped content key (journal
    /// removal), then delete the now-unrecoverable blob, then VERIFY the bytes are actually gone.
    /// Idempotent — unknown ids are skipped silently (they have nothing to shred). FAILS LOUD: if the
    /// journal save fails, a blob delete throws, or any doomed blob is still present after deletion,
    /// this THROWS `StoreError.shredIncomplete` rather than returning success — so a face crop that was
    /// not actually destroyed surfaces as a failed operation, never a silent success (ADR-0007 /
    /// issue #267, fail closed). The caller treats a throw as a failed mutation.
    func shred(captureIDs: Set<UUID>) throws
    /// Launch-time reconciliation (the ADR-0005/0006 journal pattern): shred every sidecar whose
    /// capture id is NOT in the live roster (orphans from an abandoned enrolment session or an
    /// interrupted shred), prune journal records whose blob vanished, and delete stray blob files with
    /// no record. Logs loudly whenever it repairs anything — an orphan is a lifecycle bug signal.
    func reconcile(liveCaptureIDs: Set<UUID>)
    /// NAMED SEAM, deliberately unused today: decrypt one sidecar for LOCAL RE-EMBEDDING when the
    /// embedding model is upgraded — decrypt-use (b) of the two named in PROTOCOL §4.8 (Carl's call,
    /// 2026-06-11: re-embedding is a permitted use). Re-embedding reads the `matcherRect` region of a
    /// masked-context sidecar, or the whole image of a bare-crop one. The model-upgrade path that will
    /// call this does not exist yet; this seam exists so that path never has to invent a new decrypt route.
    func loadForReEmbedding(forCaptureID id: UUID) throws -> SidecarImage
    /// Developer readout only: how many sidecars exist and their total ciphertext bytes on disk.
    func stats() -> (count: Int, bytes: Int)
}

/// On-device encrypted store for enrolment-capture face-crop sidecars (ADR-0007 / PROTOCOL §4.8 as
/// amended 2026-06-11).
///
/// Each owned enrolment capture may carry exactly ONE stored image: the SUBJECT-MASKED context crop
/// (everything outside the subject's area blurred BEFORE sealing — the spec §10 mask) with a
/// `matcherRect` locating the tight aligned matcher crop within it, or — the fallback and the legacy
/// pre-b2 form — the bare tight aligned matcher crop alone. Never the full frame, never an unmasked
/// wider crop: an unmasked context image never exists on disk, on any path. The posture mirrors
/// the encrypted pocket store wholesale (the same `BlobCrypto` AES-GCM sealing, the same per-file
/// content key wrapped under a Keychain-held device store key, the same `EncryptedBlobStore` complete
/// file protection + backup exclusion, the same journal-holds-the-wrapped-key crypto-shred):
///
///   - **Encryption:** AES-GCM under a fresh per-file content key; the content key is wrapped under the
///     device store key (Keychain, `WhenUnlockedThisDeviceOnly`, non-synchronizable) and held ONLY in
///     the encrypted journal — removing the record destroys the key, which IS the crypto-shred.
///   - **At rest:** `NSFileProtectionComplete` on the directory, every blob, and the journal; every
///     file `isExcludedFromBackup`. Nothing here is ever exported, synced, or transmitted.
///   - **Lifecycle:** 1:1 with the capture. `RosterStore` shreds on every path that drops a capture
///     (budget eviction, recapture replacement, person delete) and reconciles orphans at launch.
///   - **Decrypt uses:** exactly two (owner display, future re-embedding) — see the protocol methods.
///
/// Thread-safe: a single lock serialises every journal read-modify-write (the camera queue writes at
/// enrolment commit, the roster store's serial queue shreds, the main thread reads for display).
final class CaptureSidecarStore: CaptureSidecarStoring {

    /// One sidecar's metadata. Holds the wrapped content key — removing the record is the crypto-shred
    /// (the key is gone, the blob becomes unrecoverable ciphertext). Internal (not private) so the
    /// journal-schema decode-compat tests can exercise it directly.
    struct SidecarRecord: Codable, Equatable {
        /// The matcher-rect journal field, as four explicit numbers so the encrypted journal's schema
        /// is self-describing and stable (never CGRect's container encoding).
        struct MatcherRect: Codable, Equatable {
            let x: Double, y: Double, width: Double, height: Double
            init(_ rect: CGRect) {
                x = rect.minX; y = rect.minY; width = rect.width; height = rect.height
            }
            var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
        }

        let id: UUID                 // == the QualityCapture id, the 1:1 lifecycle key
        let wrappedContentKey: Data
        let blob: String
        let createdAt: Date
        /// Where the tight aligned matcher crop sits inside the stored image (its own pixel coords,
        /// top-left origin). OPTIONAL with lenient decode: pre-b2 journal records carry no such key and
        /// decode to nil — the legacy bare-tight-crop form, which stays valid and renders full-bleed.
        let matcherRect: MatcherRect?

        init(id: UUID, wrappedContentKey: Data, blob: String, createdAt: Date,
             matcherRect: MatcherRect?) {
            self.id = id
            self.wrappedContentKey = wrappedContentKey
            self.blob = blob
            self.createdAt = createdAt
            self.matcherRect = matcherRect
        }
    }

    private let directory: URL
    private let blobs: EncryptedBlobStore
    private let storeKey: SymmetricKey
    private let journalURL: URL
    private let lock = NSLock()

    /// Always-on logger. Sidecar lifecycle failures are privacy-load-bearing (a shred that silently
    /// fails leaves a face crop on disk past its capture), so they must be visible in device logs.
    /// Messages carry ids and counts only — never pixels, never key material.
    private static let log = Logger(subsystem: "camera.myclick", category: "sidecar")

    /// The production store: sidecars live in their own Application Support subdirectory, keyed by a
    /// dedicated Keychain service (separate from the pocket's, so neither store's key lifecycle can
    /// disturb the other's). Fails loud — a sidecar store we cannot open means the shred contract
    /// cannot be honoured, and silently degrading would strand encrypted face crops with no lifecycle.
    static func production() -> CaptureSidecarStore {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FaceCropSidecars", isDirectory: true)
        do {
            return try CaptureSidecarStore(directory: dir, keyProvider: productionKeyProvider())
        } catch {
            // Same fail-loud posture as the roster encryption key: a store that cannot open would
            // break the §4.8 shred/reconcile contract, and that is not a state to limp along in.
            fatalError("CaptureSidecarStore: could not establish the sidecar store: \(error)")
        }
    }

    /// The key source for `production()`. On a device this is always the Keychain. On the iOS
    /// Simulator outside XCTest (the real app + DEBUG rigs, which have no Keychain entitlement and
    /// would otherwise SIGTRAP with -34018 on launch) it is a deterministic in-process key — see
    /// `SimulatorDevStoreKeys` (issue #272). Compiled out of device/release builds entirely.
    private static func productionKeyProvider() -> StoreKeyProviding {
        #if targetEnvironment(simulator)
        if SimulatorDevStoreKeys.isActive {
            return InMemoryStoreKeyProvider(key: SimulatorDevStoreKeys.sidecar)
        }
        #endif
        return KeychainStoreKeyProvider(service: "camera.myclick.sidecar",
                                        account: "device-store-key")
    }

    init(directory: URL, keyProvider: StoreKeyProviding) throws {
        self.directory = directory
        self.storeKey = try keyProvider.storeKey()
        self.blobs = try EncryptedBlobStore(directory: directory)
        self.journalURL = directory.appendingPathComponent("sidecars.journal.enc")
    }

    // MARK: - CaptureSidecarStoring

    func put(_ jpegData: Data, forCaptureID id: UUID, matcherRect: CGRect?) throws {
        let contentKey = SymmetricKey(size: .bits256)
        let blobName = "\(id.uuidString).crop.enc"
        let sealed = try BlobCrypto.seal(jpegData, with: contentKey)
        let record = SidecarRecord(id: id,
                                   wrappedContentKey: try BlobCrypto.wrap(contentKey, under: storeKey),
                                   blob: blobName,
                                   createdAt: Date(),
                                   matcherRect: matcherRect.map(SidecarRecord.MatcherRect.init))
        lock.lock(); defer { lock.unlock() }
        try blobs.write(sealed, name: blobName)
        var records = try loadJournal()
        if let i = records.firstIndex(where: { $0.id == id }) { records[i] = record }
        else { records.append(record) }
        try saveJournal(records)
    }

    func loadSidecar(forCaptureID id: UUID) throws -> SidecarImage {
        // Decrypt-use (a): owner display only. The plaintext exists in memory for exactly as long as
        // the returned CGImage is alive; nothing is cached and nothing plaintext is written.
        try decrypt(id)
    }

    func loadForReEmbedding(forCaptureID id: UUID) throws -> SidecarImage {
        // Decrypt-use (b), the NAMED re-embedding seam (PROTOCOL §4.8). No caller exists yet — the
        // model-upgrade path will be built against this method, never against a new decrypt route.
        // It re-extracts from the matcherRect region (or the whole image of a bare-crop sidecar).
        try decrypt(id)
    }

    func hasSidecar(forCaptureID id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ((try? loadJournal()) ?? []).contains { $0.id == id }
    }

    func shred(captureIDs: Set<UUID>) throws {
        guard !captureIDs.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        let records: [SidecarRecord]
        do { records = try loadJournal() } catch {
            // The journal is the keystore: if we cannot read it we cannot confirm a single key was
            // destroyed, so a shred we cannot prove must FAIL, not silently return success.
            Self.log.error("sidecar shred could not read the journal: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        let doomed = records.filter { captureIDs.contains($0.id) }
        guard !doomed.isEmpty else { return }   // nothing to shred for these ids (idempotent)
        do {
            // Key destruction FIRST (drop the records and their wrapped keys), then file removal —
            // the exact pocket-store order, so an interruption between the two leaves unrecoverable
            // ciphertext (cleaned by reconcile), never a keyed blob without a lifecycle.
            try saveJournal(records.filter { !captureIDs.contains($0.id) })
            for record in doomed {
                try blobs.delete(name: record.blob)
            }
        } catch {
            // A throw here means the bytes may still be on disk WITH a recoverable record (if the
            // journal save threw) — report it loudly as a failed shred rather than swallowing it.
            Self.log.error("sidecar shred failed for \(doomed.count, privacy: .public) capture(s): \(error.localizedDescription, privacy: .public)")
            throw StoreError.shredIncomplete(doomed.map(\.id))
        }
        // VERIFY the bytes are actually gone — a non-throwing delete that nonetheless left the file
        // present (the silent-failure mode #267 names) must still surface as a failed shred. Fail
        // closed: any doomed blob still on disk is an unshredded face crop.
        let stillPresent = doomed.filter { blobs.exists(name: $0.blob) }
        guard stillPresent.isEmpty else {
            Self.log.error("sidecar shred left \(stillPresent.count, privacy: .public) blob(s) on disk after delete; failing loud")
            throw StoreError.shredIncomplete(stillPresent.map(\.id))
        }
    }

    func reconcile(liveCaptureIDs: Set<UUID>) {
        lock.lock(); defer { lock.unlock() }
        let records: [SidecarRecord]
        do { records = try loadJournal() } catch {
            // An unreadable journal means every wrapped content key is gone already — the blobs are
            // unrecoverable ciphertext. Loudly start the journal afresh and sweep the stray files.
            Self.log.error("sidecar journal unreadable at reconcile; starting fresh and sweeping blobs: \(error.localizedDescription, privacy: .public)")
            // FAIL LOUD, don't swallow (issue #444): a `saveJournal([])` that itself fails (disk full, a
            // write blocked while the device is locked) previously vanished under `try?`, so the corrupt
            // journal survived and this same branch re-ran every launch — a silent loop with orphan blobs
            // accumulating and no signal. We cannot throw here (reconcile is a non-throwing launch sweep,
            // called from `RosterStore.init`), but a reset failure MUST be visible: log it at `.fault` so
            // it surfaces in crash reports and device diagnostics.
            do {
                try saveJournal([])
                sweepStrayBlobs(referenced: [])
                Self.log.info("sidecar journal reset succeeded after unreadable journal")
            } catch {
                Self.log.fault("sidecar journal RESET FAILED after unreadable journal — orphan blobs may accumulate: \(error.localizedDescription, privacy: .public)")
            }
            return
        }

        // 1. Orphans: a record whose capture id is no longer live (an abandoned enrolment session, an
        //    interrupted shred). Crypto-shred them — keys out of the journal first, then the files.
        let orphans = records.filter { !liveCaptureIDs.contains($0.id) }
        // 2. Vanished blobs: a record whose file is gone has nothing left to protect — prune it.
        let vanished = records.filter { liveCaptureIDs.contains($0.id) && !blobs.exists(name: $0.blob) }
        let kept = records.filter { record in
            liveCaptureIDs.contains(record.id) && blobs.exists(name: record.blob)
        }
        if kept.count != records.count {
            // Loud by design (no silent fallback): a non-empty repair means some lifecycle path failed
            // to shred 1:1 at the moment its capture dropped — visible in device logs, not swallowed.
            Self.log.error("sidecar reconcile: shredding \(orphans.count, privacy: .public) orphan(s), pruning \(vanished.count, privacy: .public) record(s) with missing blobs")
            do {
                try saveJournal(kept)
                for record in orphans { try blobs.delete(name: record.blob) }
            } catch {
                Self.log.error("sidecar reconcile failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        // 3. Stray blob files with no journal record: already keyless ciphertext; remove the bytes.
        sweepStrayBlobs(referenced: Set(kept.map(\.blob)))
    }

    func stats() -> (count: Int, bytes: Int) {
        lock.lock(); defer { lock.unlock() }
        let records = (try? loadJournal()) ?? []
        let bytes = records.reduce(0) { total, record in
            let url = directory.appendingPathComponent(record.blob)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            return total + ((attrs?[.size] as? NSNumber)?.intValue ?? 0)
        }
        return (records.count, bytes)
    }

    // MARK: - Internals

    private func decrypt(_ id: UUID) throws -> SidecarImage {
        lock.lock()
        let record = ((try? loadJournal()) ?? []).first { $0.id == id }
        lock.unlock()
        guard let record else { throw StoreError.itemNotFound(id) }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let plaintext = try BlobCrypto.open(try blobs.read(name: record.blob), with: key)
        return SidecarImage(image: try ImageCodec.decode(plaintext),
                            matcherRect: record.matcherRect?.cgRect)
    }

    /// Decode one journal payload (the plaintext JSON inside the sealed journal file). Internal seam for
    /// the schema decode-compat tests — pre-b2 records carry no `matcherRect` key and MUST decode with
    /// `matcherRect == nil` (the lenient legacy form), never throw.
    static func decodeRecords(_ plaintext: Data) throws -> [SidecarRecord] {
        try JSONDecoder().decode([SidecarRecord].self, from: plaintext)
    }

    /// Delete every `.crop.enc` file not referenced by a journal record. Caller holds `lock`.
    private func sweepStrayBlobs(referenced: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".crop.enc") && !referenced.contains(name) {
            Self.log.error("sidecar reconcile: deleting stray keyless blob \(name, privacy: .public)")
            try? blobs.delete(name: name)
        }
    }

    /// Whole-file AES-GCM journal under the store key, like `PocketJournal` (tens of records, not
    /// thousands — a roster of a few people x a few sets x 10 cells). Callers hold `lock`.
    private func loadJournal() throws -> [SidecarRecord] {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return [] }
        let ciphertext = try Data(contentsOf: journalURL)
        let plaintext = try BlobCrypto.open(ciphertext, with: storeKey)
        do { return try JSONDecoder().decode([SidecarRecord].self, from: plaintext) }
        catch { throw StoreError.journalCorrupt }
    }

    private func saveJournal(_ records: [SidecarRecord]) throws {
        let plaintext = try JSONEncoder().encode(records)
        let ciphertext = try BlobCrypto.seal(plaintext, with: storeKey)
        // Shared at-rest primitive (issue #449): `NSFileProtectionComplete` + backup exclusion, atomically.
        try FileProtection.writeProtected(ciphertext, to: journalURL)
    }
}
