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
    /// under a fresh per-file content key (wrapped by the device store key) before they touch the
    /// local cache; the caller zeroes its plaintext buffer after this returns. Re-putting the same id
    /// replaces.
    ///
    /// `personID` is the owned person this enrolment crop belongs to (#473). It keys the SERVER mirror
    /// (the per-file key is re-wrapped under the person's vault-recoverable CONTENT KEY and uploaded as
    /// opaque ciphertext) so the crop survives uninstall+reinstall and device migration. The server
    /// mirror is best-effort and asynchronous — a mirror failure is logged loudly and never fails the
    /// capture (matching the existing "a missing sidecar shows honestly as a dashed placeholder"
    /// posture); the local cache write is the synchronous, fail-loud part.
    func put(_ jpegData: Data, forCaptureID id: UUID, personID: UUID, matcherRect: CGRect?) throws
    /// Decrypt one sidecar for ON-SCREEN DISPLAY TO THE CAPTURE'S OWNER in the roster/enrolment UI —
    /// decrypt-use (a) of exactly two named in PROTOCOL §4.8. The decoded image lives in memory only;
    /// views release it when they disappear. On a LOCAL cache miss this throws `itemNotFound` (the
    /// synchronous seam stays pure); the async `loadSidecarRecovering` is the server-recovering form.
    func loadSidecar(forCaptureID id: UUID) throws -> SidecarImage
    /// Whether a sidecar exists in the LOCAL cache for this capture id (drives the gallery's
    /// crop-vs-dashed-placeholder affordance without decrypting anything). A cold-start cache that has
    /// not yet been rebuilt from the server returns `false` until `rebuildCacheFromServer` runs.
    func hasSidecar(forCaptureID id: UUID) -> Bool
    /// Crypto-shred the sidecars for these capture ids: destroy each wrapped content key (journal
    /// removal), then delete the now-unrecoverable local blob, then VERIFY the bytes are actually gone,
    /// AND shred the SERVER copy (#473). Idempotent — unknown ids are skipped silently (they have
    /// nothing to shred). FAILS LOUD: if the journal save fails, a blob delete throws, or any doomed
    /// blob is still present after deletion, this THROWS `StoreError.shredIncomplete` rather than
    /// returning success — so a face crop that was not actually destroyed surfaces as a failed
    /// operation, never a silent success (ADR-0007 / issue #267, fail closed). The server shred is
    /// best-effort and asynchronous (the local crypto-shred is the load-bearing destruction; the
    /// server row is opaque ciphertext that is unrecoverable once the content key is destroyed on a
    /// person delete) — a server-shred failure is logged loudly, never swallowed. The caller treats a
    /// throw as a failed mutation.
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
    /// Developer readout only: how many sidecars exist locally and their total ciphertext bytes on disk.
    func stats() -> (count: Int, bytes: Int)
}

/// The async server-recovery surface (#473). Default-implemented as no-ops on `CaptureSidecarStoring`
/// so the in-memory test/rig fakes need not adopt it; the production `CaptureSidecarStore` overrides
/// both. Kept SEPARATE from the synchronous protocol so the camera-queue call sites (which are sync)
/// stay unchanged, while the cold-start rebuild + the on-demand recovering load are async.
extension CaptureSidecarStoring {
    /// Rebuild the local cache from the server's mirrored crops (#473) — the cold-start path. For every
    /// owned capture the server holds that is ABSENT locally, fetch the ciphertext + the per-file key
    /// (wrapped under the person's content key), recover the content key (vault-first), unwrap, decrypt,
    /// and repopulate the local cache. Best-effort and idempotent; a per-capture recovery failure is
    /// logged and skipped (the rest still rebuild). No-op by default.
    func rebuildCacheFromServer(liveCaptureIDs: Set<UUID>) async {}
    /// Load one sidecar for owner display, RECOVERING it from the server on a local cache miss (#473).
    /// Tries the synchronous local cache first; on a miss fetches the single server row, recovers the
    /// content key, decrypts, repopulates the local cache, and returns the image. Throws
    /// `itemNotFound` only when the capture is on neither the device nor the server. No server
    /// recovery by default (delegates to the synchronous `loadSidecar`).
    func loadSidecarRecovering(forCaptureID id: UUID, personID: UUID) async throws -> SidecarImage {
        try loadSidecar(forCaptureID: id)
    }
}

/// Recovers an OWNED person's vault-recoverable CONTENT KEY (#473) — the key the crop's per-file key is
/// wrapped under for the server mirror. The production binding is `CryptoCore`
/// (`recoverOwnedContentKeyVaultFirst` via the home Click), so the recovery rides the exact same vault
/// escrow that already locks the person's embeddings + name; a test substitutes an in-memory double.
/// SEPARATE from the store so the store does no crypto-core wiring itself (composition stays in
/// `production()` / `Backend`), and so the (network-bound) recovery is injectable + cacheable.
protocol PersonContentKeyRecovering: Sendable {
    /// Recover the person's content key — the value the person's embeddings + name are already sealed
    /// under (vault-first, home-Click-independent). Throws when the key cannot be recovered (never a
    /// fresh/degenerate key — fail loud), so the server mirror simply does not happen rather than
    /// uploading a crop no one could later decrypt.
    func recoverContentKey(personID: UUID) async throws -> SymmetricKey
}

/// The server mirror surface for owned enrolment crops (#473) — opaque ciphertext only, the three
/// family-6 RPCs (migration 0037). The production binding is `ApiClient`; a test substitutes a double.
/// The store never builds RPC params or touches base64 newlines itself — that translation lives here.
protocol EnrolmentCropMirroring: Sendable {
    /// Mirror one crop: the AES-GCM-sealed payload + the per-file key wrapped under the person content
    /// key, both opaque (base64 over the wire). Idempotent upsert on `captureID`.
    func uploadCrop(captureID: UUID, personID: UUID, cropCiphertext: Data, wrappedFileKey: Data, modelVersion: String?) async throws
    /// Fetch every owned crop the server holds (cold-start rebuild). Per capture: the ciphertext + the
    /// per-file key wrapped under the person content key + the owning person id (so the content key can
    /// be recovered) — all opaque bytes.
    func fetchAllCrops() async throws -> [ServerCropRow]
    /// Crypto-shred companion: delete one owned capture's server crop blob. Idempotent.
    func shredCrop(captureID: UUID) async throws
}

/// One server-held crop row decoded into opaque bytes (#473) — the `EnrolmentCropMirroring` shape, with
/// the base64 newlines already stripped (the `ApiClient` adapter handles `.ignoreUnknownCharacters`).
struct ServerCropRow: Sendable {
    let captureID: UUID
    let personID: UUID
    let cropCiphertext: Data
    let wrappedFileKey: Data
    let modelVersion: String?
}

/// The `EnrolmentCropMirroring` production adapter over `ApiClient` (#473): pure base64 ⇄ Data
/// translation, exactly like `ApiClientStoragePort`. Holds no key and does no cryptography — the store
/// seals the payload and wraps the per-file key under the content key before the bytes reach here.
struct ApiClientEnrolmentCropMirror: EnrolmentCropMirroring {
    let api: ApiClient
    /// The same `encode(bytea,'base64')`-with-newlines decode discipline as every other server-base64
    /// read (the `ApiClientStoragePort.decodeServerBase64` pattern): the default `Data(base64Encoded:)`
    /// rejects whitespace and returns nil, so multi-line server blobs MUST decode with
    /// `.ignoreUnknownCharacters`. Mocks never reproduce the newlines, so this is device-only-truth.
    private static func decodeServerBase64(_ base64: String) -> Data? {
        Data(base64Encoded: base64, options: .ignoreUnknownCharacters)
    }

    func uploadCrop(captureID: UUID, personID: UUID, cropCiphertext: Data, wrappedFileKey: Data, modelVersion: String?) async throws {
        try await api.storeEnrolmentCropSidecar(
            captureID: captureID,
            personID: personID,
            cropCiphertextBase64: cropCiphertext.base64EncodedString(),
            wrappedFileKeyBase64: wrappedFileKey.base64EncodedString(),
            modelVersion: modelVersion)
    }

    func fetchAllCrops() async throws -> [ServerCropRow] {
        try await api.fetchMyEnrolmentCropSidecars().compactMap { row in
            // A row whose opaque bytes won't decode is a corrupt server blob — skip it (fail-closed:
            // that one capture stays a dashed placeholder), never crash the whole rebuild.
            guard let crop = Self.decodeServerBase64(row.cropCiphertextBase64),
                  let key = Self.decodeServerBase64(row.wrappedFileKeyBase64) else {
                return nil
            }
            return ServerCropRow(captureID: row.captureID, personID: row.personID,
                                 cropCiphertext: crop, wrappedFileKey: key,
                                 modelVersion: row.modelVersion)
        }
    }

    func shredCrop(captureID: UUID) async throws {
        try await api.shredEnrolmentCropSidecar(captureID: captureID)
    }
}

/// The sealed-on-disk / sealed-on-server crop payload (#473): the matcher-rect metadata MUST travel
/// WITH the crop so the server schema stays purely opaque (ciphertext + wrapped key only). We prepend a
/// small self-describing header to the JPEG bytes BEFORE sealing, so decrypt → parse header → recover
/// `matcherRect` + jpeg. Wire layout (all big-endian):
///
///   [4 bytes magic 'MCS1'] [4 bytes UInt32 headerLength] [headerLength bytes JSON header] [JPEG bytes]
///
/// The JSON header is a tiny object (`matcherRect` as four doubles, optional). A payload that does NOT
/// start with the magic is treated as a BARE JPEG with no header — the legacy form a pre-#473 local
/// blob would have, decoded full-bleed with `matcherRect == nil` (the same lenient legacy posture the
/// journal's optional `matcherRect` already has).
enum SidecarPayloadCodec {
    private static let magic = Data("MCS1".utf8)   // 4 bytes

    /// A decoded header — `matcherRect` (top-left pixel coords) optional, mirroring `SidecarImage`.
    private struct Header: Codable {
        struct Rect: Codable { let x, y, width, height: Double }
        let matcherRect: Rect?
    }

    /// Pack `matcherRect` (optional) + the JPEG bytes into one sealable payload.
    static func pack(jpeg: Data, matcherRect: CGRect?) throws -> Data {
        let header = Header(matcherRect: matcherRect.map {
            Header.Rect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height)
        })
        let headerJSON = try JSONEncoder().encode(header)
        guard headerJSON.count <= UInt32.max else { throw StoreError.codec }
        var out = Data()
        out.append(magic)
        var length = UInt32(headerJSON.count).bigEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(headerJSON)
        out.append(jpeg)
        return out
    }

    /// Parse a payload back into `(jpeg, matcherRect)`. A payload without the magic prefix is a bare
    /// JPEG (legacy / no header) — returned as-is with `matcherRect == nil`. A malformed header throws.
    static func unpack(_ payload: Data) throws -> (jpeg: Data, matcherRect: CGRect?) {
        guard payload.count >= magic.count + 4, payload.prefix(magic.count) == magic else {
            // No magic → a bare JPEG with no header (the legacy full-bleed form). Never throw on this.
            return (payload, nil)
        }
        let lengthStart = payload.index(payload.startIndex, offsetBy: magic.count)
        let lengthBytes = payload[lengthStart..<payload.index(lengthStart, offsetBy: 4)]
        let headerLength = Int(lengthBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        let headerStart = payload.index(lengthStart, offsetBy: 4)
        guard let headerEnd = payload.index(headerStart, offsetBy: headerLength, limitedBy: payload.endIndex) else {
            throw StoreError.codec
        }
        let headerJSON = payload[headerStart..<headerEnd]
        let header = try JSONDecoder().decode(Header.self, from: Data(headerJSON))
        let jpeg = Data(payload[headerEnd...])
        let rect = header.matcherRect.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        return (jpeg, rect)
    }
}

/// On-device encrypted CACHE for enrolment-capture face-crop sidecars, mirrored E2EE to the server so an
/// owner's enrolment imagery survives uninstall+reinstall and device migration (ADR-0007 / PROTOCOL §4.8
/// as amended 2026-06-11; #473).
///
/// Each owned enrolment capture carries exactly ONE stored image: the SUBJECT-MASKED context crop
/// (everything outside the subject's area blurred BEFORE sealing — the spec §10 mask) with a
/// `matcherRect` locating the tight aligned matcher crop within it, or — the fallback and the legacy
/// pre-b2 form — the bare tight aligned matcher crop alone. Never the full frame, never an unmasked
/// wider crop: an unmasked context image never exists on disk, on any path.
///
///   - **Encryption (both copies):** the crop (matcher-rect header + JPEG) is AES-GCM-sealed under a
///     fresh per-file key. For the LOCAL cache the per-file key is wrapped under the device store key
///     (Keychain, `WhenUnlockedThisDeviceOnly`) and held in the encrypted journal — removing the record
///     destroys that wrap, which IS the local crypto-shred. For the SERVER mirror (#473) the SAME
///     per-file key is re-wrapped under the PERSON'S CONTENT KEY (vault-recoverable, §6.3) — never the
///     device store key — and uploaded with the ciphertext as opaque blobs; the server holds neither
///     the content key nor the device store key, so it can decrypt nothing.
///   - **At rest (local):** `NSFileProtectionComplete` on the directory, every blob, and the journal;
///     every file `isExcludedFromBackup` (the server mirror is the durability path, not iCloud backup).
///   - **Lifecycle:** 1:1 with the capture. `RosterStore` shreds on every path that drops a capture
///     (budget eviction, recapture replacement, person delete) and reconciles orphans at launch; the
///     shred destroys the local wrap AND the server row. A person delete crypto-shreds the content key,
///     which renders every server crop under it unrecoverable ciphertext regardless of the row delete.
///   - **Cold start:** the local cache is rebuilt from the server (`rebuildCacheFromServer`); a cache
///     miss in the recovering load fetches the single server row and repopulates.
///   - **Decrypt uses:** exactly two (owner display, future re-embedding) — see the protocol methods.
///
/// Thread-safe: a single lock serialises every journal read-modify-write (the camera queue writes at
/// enrolment commit, the roster store's serial queue shreds, the main thread reads for display).
final class CaptureSidecarStore: CaptureSidecarStoring {

    /// One sidecar's metadata. Holds the wrapped content key — removing the record is the local
    /// crypto-shred (the key is gone, the local blob becomes unrecoverable ciphertext). Internal (not
    /// private) so the journal-schema decode-compat tests can exercise it directly.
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
        /// The per-file key wrapped under the DEVICE STORE KEY — the LOCAL-cache wrap. The recoverable
        /// (server) wrap under the person content key is NOT held here; it lives only on the server.
        let wrappedContentKey: Data
        let blob: String
        let createdAt: Date
        /// Where the tight aligned matcher crop sits inside the stored image (its own pixel coords,
        /// top-left origin). OPTIONAL with lenient decode: pre-b2 journal records carry no such key and
        /// decode to nil — the legacy bare-tight-crop form, which stays valid and renders full-bleed.
        let matcherRect: MatcherRect?
        /// The owned person this capture belongs to (#473) — keys the server mirror + lets a cache miss
        /// recover the content key. OPTIONAL with lenient decode: a pre-#473 local record carries no
        /// `personID` and decodes to nil (its crop is local-only, never mirrored — acceptable: those
        /// captures predate the server-store feature and are recovered by re-enrolment if lost).
        let personID: UUID?

        init(id: UUID, wrappedContentKey: Data, blob: String, createdAt: Date,
             matcherRect: MatcherRect?, personID: UUID?) {
            self.id = id
            self.wrappedContentKey = wrappedContentKey
            self.blob = blob
            self.createdAt = createdAt
            self.matcherRect = matcherRect
            self.personID = personID
        }
    }

    private let directory: URL
    private let blobs: EncryptedBlobStore
    private let storeKey: SymmetricKey
    private let journalURL: URL
    private let lock = NSLock()

    /// The vault-recoverable content-key recovery seam (#473) — `nil` disables the server mirror
    /// entirely (the dev rigs / unit tests that exercise pure local sidecar logic). Production wires
    /// the real `CryptoCore`-backed recovery via `production(...)`.
    private let contentKeys: PersonContentKeyRecovering?
    /// The opaque server mirror (#473) — `nil` disables it. Production wires `ApiClient`.
    private let mirror: EnrolmentCropMirroring?
    /// The model version stamped on a mirrored crop (for a future re-embed pass). Production passes
    /// `Backend.embedderModelVersion`; nil where unknown.
    private let modelVersion: String?

    /// Always-on logger. Sidecar lifecycle failures are privacy-load-bearing (a shred that silently
    /// fails leaves a face crop on disk past its capture), so they must be visible in device logs.
    /// Messages carry ids and counts only — never pixels, never key material.
    private static let log = Logger(subsystem: "camera.myclick", category: "sidecar")

    /// The production store: sidecars live in their own Application Support subdirectory, keyed by a
    /// dedicated Keychain service (separate from the pocket's, so neither store's key lifecycle can
    /// disturb the other's). Fails loud — a sidecar store we cannot open means the shred contract
    /// cannot be honoured, and silently degrading would strand encrypted face crops with no lifecycle.
    ///
    /// `contentKeys` + `mirror` wire the #473 server mirror: the per-file key is re-wrapped under the
    /// person's vault-recoverable content key and the ciphertext mirrored to the server so the crop
    /// survives reinstall. Both default to the live `Backend` collaborators; pass `nil` to disable the
    /// mirror (a local-only store).
    static func production(
        contentKeys: PersonContentKeyRecovering? = CryptoCoreContentKeyRecoverer(),
        mirror: EnrolmentCropMirroring? = ApiClientEnrolmentCropMirror(api: Backend.api),
        modelVersion: String? = Backend.embedderModelVersion
    ) -> CaptureSidecarStore {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FaceCropSidecars", isDirectory: true)
        do {
            return try CaptureSidecarStore(directory: dir, keyProvider: productionKeyProvider(),
                                           contentKeys: contentKeys, mirror: mirror,
                                           modelVersion: modelVersion)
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

    init(directory: URL, keyProvider: StoreKeyProviding,
         contentKeys: PersonContentKeyRecovering? = nil,
         mirror: EnrolmentCropMirroring? = nil,
         modelVersion: String? = nil) throws {
        self.directory = directory
        self.storeKey = try keyProvider.storeKey()
        self.blobs = try EncryptedBlobStore(directory: directory)
        self.journalURL = directory.appendingPathComponent("sidecars.journal.enc")
        self.contentKeys = contentKeys
        self.mirror = mirror
        self.modelVersion = modelVersion
    }

    // MARK: - CaptureSidecarStoring

    func put(_ jpegData: Data, forCaptureID id: UUID, personID: UUID, matcherRect: CGRect?) throws {
        // The sealable payload = the matcher-rect header + the JPEG, so the matcher rect travels WITH
        // the crop (the server schema stays purely opaque ciphertext + wrapped key, #473).
        let payload = try SidecarPayloadCodec.pack(jpeg: jpegData, matcherRect: matcherRect)
        let fileKey = SymmetricKey(size: .bits256)
        let blobName = "\(id.uuidString).crop.enc"
        let sealed = try BlobCrypto.seal(payload, with: fileKey)
        let record = SidecarRecord(id: id,
                                   // LOCAL cache wrap: under the device store key (the server copy is
                                   // re-wrapped under the person content key in the mirror task below).
                                   wrappedContentKey: try BlobCrypto.wrap(fileKey, under: storeKey),
                                   blob: blobName,
                                   createdAt: Date(),
                                   matcherRect: matcherRect.map(SidecarRecord.MatcherRect.init),
                                   personID: personID)
        // 1. Local cache — synchronous + fail-loud (the existing posture, unchanged).
        lock.lock()
        do {
            try blobs.write(sealed, name: blobName)
            var records = try loadJournal()
            if let i = records.firstIndex(where: { $0.id == id }) { records[i] = record }
            else { records.append(record) }
            try saveJournal(records)
        } catch {
            lock.unlock()
            throw error
        }
        lock.unlock()

        // 2. SERVER mirror (#473) — re-wrap the SAME per-file key under the person's content key and
        //    upload the ciphertext. Async + best-effort: recovering the content key is a network call,
        //    so it must not block the camera queue, and a mirror failure must not fail the capture (the
        //    local copy is intact; the crop is simply not yet durable across reinstall — the same
        //    honesty as a sidecar that is locally present but not on the server). Logged loudly.
        guard let contentKeys, let mirror else { return }   // mirror disabled (rig/test) → local-only
        let model = modelVersion
        Task.detached(priority: .utility) {
            do {
                let contentKey = try await contentKeys.recoverContentKey(personID: personID)
                let wrappedUnderContent = try BlobCrypto.wrap(fileKey, under: contentKey)
                try await mirror.uploadCrop(captureID: id, personID: personID,
                                            cropCiphertext: sealed, wrappedFileKey: wrappedUnderContent,
                                            modelVersion: model)
            } catch {
                Self.log.error("sidecar server mirror failed for capture \(id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func loadSidecar(forCaptureID id: UUID) throws -> SidecarImage {
        // Decrypt-use (a): owner display only. The plaintext exists in memory for exactly as long as
        // the returned CGImage is alive; nothing is cached and nothing plaintext is written. LOCAL
        // cache only — the async `loadSidecarRecovering` is the server-recovering form.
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
        lock.lock()
        let records: [SidecarRecord]
        do { records = try loadJournal() } catch {
            // The journal is the keystore: if we cannot read it we cannot confirm a single key was
            // destroyed, so a shred we cannot prove must FAIL, not silently return success.
            lock.unlock()
            Self.log.error("sidecar shred could not read the journal: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        let doomed = records.filter { captureIDs.contains($0.id) }
        guard !doomed.isEmpty else { lock.unlock(); return }   // nothing to shred for these ids (idempotent)
        do {
            // Key destruction FIRST (drop the records and their wrapped keys), then file removal —
            // the exact pocket-store order, so an interruption between the two leaves unrecoverable
            // ciphertext (cleaned by reconcile), never a keyed blob without a lifecycle.
            try saveJournal(records.filter { !captureIDs.contains($0.id) })
            for record in doomed {
                try blobs.delete(name: record.blob)
            }
        } catch {
            lock.unlock()
            // A throw here means the bytes may still be on disk WITH a recoverable record (if the
            // journal save threw) — report it loudly as a failed shred rather than swallowing it.
            Self.log.error("sidecar shred failed for \(doomed.count, privacy: .public) capture(s): \(error.localizedDescription, privacy: .public)")
            throw StoreError.shredIncomplete(doomed.map(\.id))
        }
        // VERIFY the bytes are actually gone — a non-throwing delete that nonetheless left the file
        // present (the silent-failure mode #267 names) must still surface as a failed shred. Fail
        // closed: any doomed blob still on disk is an unshredded face crop.
        let stillPresent = doomed.filter { blobs.exists(name: $0.blob) }
        lock.unlock()
        guard stillPresent.isEmpty else {
            Self.log.error("sidecar shred left \(stillPresent.count, privacy: .public) blob(s) on disk after delete; failing loud")
            throw StoreError.shredIncomplete(stillPresent.map(\.id))
        }
        // SERVER shred (#473) — best-effort, async, after the load-bearing LOCAL crypto-shred. The
        // server row is opaque ciphertext; once the content key is destroyed (on a person delete) it
        // is unrecoverable regardless, but the explicit delete keeps the server clean and idempotent.
        // A server-shred failure is logged loudly, never swallowed, and never fails the local shred.
        if let mirror {
            let ids = doomed.map(\.id)
            Task.detached(priority: .utility) {
                for captureID in ids {
                    do { try await mirror.shredCrop(captureID: captureID) }
                    catch {
                        Self.log.error("sidecar server shred failed for capture \(captureID.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }
    }

    func reconcile(liveCaptureIDs: Set<UUID>) {
        lock.lock(); defer { lock.unlock() }
        let records: [SidecarRecord]
        do { records = try loadJournal() } catch {
            // An unreadable journal means every wrapped content key is gone already — the blobs are
            // unrecoverable ciphertext. Loudly start the journal afresh and sweep the stray files.
            Self.log.error("sidecar journal unreadable at reconcile; starting fresh and sweeping blobs: \(error.localizedDescription, privacy: .public)")
            try? saveJournal([])
            sweepStrayBlobs(referenced: [])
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
            // NB: orphan reconcile does NOT shred the SERVER copy — the live-id set here is the LOCAL
            // roster, which on a fresh cold start (before `rebuildCacheFromServer`) is the authority on
            // what this device should hold, but is NOT authority over what the OWNER's account holds
            // across devices. Shredding the server row from a local orphan sweep would destroy a crop a
            // sibling device still wants. The server row is shred only by an explicit capture-drop
            // (`shred(captureIDs:)`) or, ultimately, the person-delete content-key destruction.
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

    // MARK: - Server recovery (#473)

    /// Cold-start cache rebuild (#473): for every owned crop the server holds that is ABSENT locally,
    /// recover the content key (vault-first), unwrap the per-file key, decrypt, and repopulate the
    /// local cache. Best-effort + idempotent: a per-capture recovery failure is logged and skipped.
    /// `liveCaptureIDs` bounds the rebuild to captures the local roster actually wants (an orphan the
    /// server still holds for a sibling device is not pulled down here). Runs OFF the lock per capture
    /// (the local writes re-take the lock), so a long network fetch never holds the journal lock.
    func rebuildCacheFromServer(liveCaptureIDs: Set<UUID>) async {
        guard let contentKeys, let mirror else { return }   // mirror disabled (rig/test) → nothing to rebuild
        let rows: [ServerCropRow]
        do { rows = try await mirror.fetchAllCrops() } catch {
            Self.log.error("sidecar cold-start fetch failed (cache stays as-is): \(error.localizedDescription, privacy: .public)")
            return
        }
        for row in rows where liveCaptureIDs.contains(row.captureID) {
            // Skip captures already cached locally — the rebuild only fills gaps (a fresh reinstall has
            // an empty cache, so every wanted row is a gap; a warm cache pulls nothing).
            lock.lock(); let present = ((try? loadJournal()) ?? []).contains { $0.id == row.captureID }; lock.unlock()
            if present { continue }
            do {
                let contentKey = try await contentKeys.recoverContentKey(personID: row.personID)
                let fileKey = try BlobCrypto.unwrap(row.wrappedFileKey, under: contentKey)
                // Open to validate the crop decrypts before we cache it, then re-wrap the per-file key
                // under the LOCAL device store key (the cache wrap) and store. The opened payload is
                // not retained — only the still-sealed ciphertext lands in the cache.
                let payload = try BlobCrypto.open(row.cropCiphertext, with: fileKey)
                let (_, rect) = try SidecarPayloadCodec.unpack(payload)
                try storeRecoveredLocally(captureID: row.captureID, personID: row.personID,
                                          sealedCiphertext: row.cropCiphertext, fileKey: fileKey,
                                          matcherRect: rect)
            } catch {
                Self.log.error("sidecar cold-start recovery failed for capture \(row.captureID.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func loadSidecarRecovering(forCaptureID id: UUID, personID: UUID) async throws -> SidecarImage {
        // Local cache first (the warm path) — no network.
        if let local = try? decrypt(id) { return local }
        guard let contentKeys, let mirror else { throw StoreError.itemNotFound(id) }
        // Miss → fetch the single server row, recover, decrypt, repopulate the cache, return.
        let rows = try await mirror.fetchAllCrops()
        guard let row = rows.first(where: { $0.captureID == id }) else { throw StoreError.itemNotFound(id) }
        let contentKey = try await contentKeys.recoverContentKey(personID: personID)
        let fileKey = try BlobCrypto.unwrap(row.wrappedFileKey, under: contentKey)
        let payload = try BlobCrypto.open(row.cropCiphertext, with: fileKey)
        let (jpeg, rect) = try SidecarPayloadCodec.unpack(payload)
        try storeRecoveredLocally(captureID: id, personID: row.personID,
                                  sealedCiphertext: row.cropCiphertext, fileKey: fileKey,
                                  matcherRect: rect)
        return SidecarImage(image: try ImageCodec.decode(jpeg), matcherRect: rect)
    }

    /// Write a server-recovered crop into the LOCAL cache (#473): the ciphertext is already sealed
    /// under the per-file key; we keep that ciphertext as-is and re-wrap the per-file key under the
    /// device store key for the cache journal. Re-takes the lock for the journal read-modify-write.
    private func storeRecoveredLocally(captureID: UUID, personID: UUID, sealedCiphertext: Data,
                                       fileKey: SymmetricKey, matcherRect: CGRect?) throws {
        let blobName = "\(captureID.uuidString).crop.enc"
        let record = SidecarRecord(id: captureID,
                                   wrappedContentKey: try BlobCrypto.wrap(fileKey, under: storeKey),
                                   blob: blobName,
                                   createdAt: Date(),
                                   matcherRect: matcherRect.map(SidecarRecord.MatcherRect.init),
                                   personID: personID)
        lock.lock(); defer { lock.unlock() }
        try blobs.write(sealedCiphertext, name: blobName)
        var records = try loadJournal()
        if let i = records.firstIndex(where: { $0.id == captureID }) { records[i] = record }
        else { records.append(record) }
        try saveJournal(records)
    }

    // MARK: - Internals

    private func decrypt(_ id: UUID) throws -> SidecarImage {
        lock.lock()
        let record = ((try? loadJournal()) ?? []).first { $0.id == id }
        lock.unlock()
        guard let record else { throw StoreError.itemNotFound(id) }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let payload = try BlobCrypto.open(try blobs.read(name: record.blob), with: key)
        // Parse the matcher-rect header out of the payload (#473). A legacy bare-JPEG blob (pre-#473,
        // no header) unpacks to (whole image, nil), and the journal's own `matcherRect` is used when
        // present as the authoritative source for a header-less record.
        let (jpeg, headerRect) = try SidecarPayloadCodec.unpack(payload)
        return SidecarImage(image: try ImageCodec.decode(jpeg),
                            matcherRect: record.matcherRect?.cgRect ?? headerRect)
    }

    /// Decode one journal payload (the plaintext JSON inside the sealed journal file). Internal seam for
    /// the schema decode-compat tests — pre-b2 records carry no `matcherRect`/`personID` key and MUST
    /// decode with those `== nil` (the lenient legacy form), never throw.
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
        try ciphertext.write(to: journalURL, options: [.atomic, .completeFileProtection])
        var url = journalURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}

/// The production `PersonContentKeyRecovering` (#473): recovers an owned person's vault-recoverable
/// content key through `CryptoCore`. Bound to the app-wide `Backend.crypto`, the auth account id, and
/// the persisted home (family) Click — exactly as the name/age-band re-seal recovers it
/// (`recoverOwnedContentKey` → `recoverOwnedContentKeyVaultFirst`). The recovery is vault-FIRST and
/// home-Click-INDEPENDENT, so it works even when the home Click is stale/duplicate (#337/#472); the home
/// Click id only matters as the group-key fallback target. A short in-process cache avoids a network
/// round-trip per crop in a multi-capture enrolment sitting.
final class CryptoCoreContentKeyRecoverer: PersonContentKeyRecovering {
    private let crypto: CryptoCore
    private let auth: AuthService
    private let homeClick: HomeClickStore
    private let cache = NSCache<NSUUID, ContentKeyBox>()

    /// Box so the `SymmetricKey` can live in `NSCache` (which needs a class). The key bytes are held
    /// only in memory and only for the app's lifetime — the same residency as the bootstrapped vault
    /// key the recovery used to derive it.
    private final class ContentKeyBox { let key: SymmetricKey; init(_ key: SymmetricKey) { self.key = key } }

    /// Raised when there is no signed-in account or no home (family) Click stamped yet (#473) — the
    /// content key cannot be recovered, so the server mirror does not happen. Fail loud, never a fresh
    /// or degenerate key (a crop no one could later decrypt must never be uploaded).
    struct NoRecoveryContextError: Error {}

    /// Production: the shared `CryptoCore` + the auth surface (account id) + the persisted home (family)
    /// Click store. The home Click is the person's enrolment Click; the vault-first path makes the exact
    /// Click largely moot (the vault wrap is home-Click-independent) but it remains the fallback target.
    init(crypto: CryptoCore = Backend.crypto,
         auth: AuthService = Backend.auth,
         homeClick: HomeClickStore = AppSettingsHomeClickStore()) {
        self.crypto = crypto
        self.auth = auth
        self.homeClick = homeClick
    }

    func recoverContentKey(personID: UUID) async throws -> SymmetricKey {
        if let cached = cache.object(forKey: personID as NSUUID) { return cached.key }
        guard let accountID = await auth.currentAccountID(),
              let clickID = homeClick.homeClickID(forAccount: accountID) else {
            throw NoRecoveryContextError()
        }
        let key = try await crypto.recoverOwnedContentKey(personID: personID, fromFamilyClick: clickID)
        cache.setObject(ContentKeyBox(key), forKey: personID as NSUUID)
        return key
    }
}
