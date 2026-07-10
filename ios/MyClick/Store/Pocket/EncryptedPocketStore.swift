import Foundation
import CryptoKit
import CoreGraphics
import os

/// The encrypted pocket — the persistent backing store for undecided Light Table
/// frames. Headless: no camera, no UI. Per ADR-0006 / PROTOCOL.md §8.8-8.9.
///
/// SENDABLE (burst-perf optimisation #4 — concurrent pocket writes): every stored member is an
/// IMMUTABLE value type — `let directory: URL`, `let storeKey: SymmetricKey` (both `Sendable`), and the two
/// helpers (`blobs: EncryptedBlobStore`, `journal: PocketJournal`) are plain structs whose own members are
/// likewise immutable value types (a `URL`, a `SymmetricKey`). The class holds NO mutable state, so there is
/// nothing for concurrent calls to race ON the store object itself. ON DISK, concurrent `putUndecided` calls
/// only ever touch DISTINCT `<id>.{orig,render,thumb,meta}.enc` files — each capture mints a fresh `UUID`, so
/// two overlapping writes never name the same path (ADR-0008: per-item sealed sidecars retired the shared
/// monolithic journal precisely so "writes for different items never contend"). Hence the store is safe to
/// cross a `Task.detached` boundary and be called concurrently from `persistToPocket`. (`shred`/`commit`/
/// `setOrder`/`setState`/`update` are user-action paths that are never invoked concurrently with a capture
/// burst — only `putUndecided` runs during a burst — so the distinct-file argument is sufficient for the
/// concurrency this optimisation introduces.)
final class EncryptedPocketStore: @unchecked Sendable {
    private let blobs: EncryptedBlobStore
    private let journal: PocketJournal
    private let storeKey: SymmetricKey
    private let directory: URL

    /// Always-on logger. A migration/reconcile failure is a data-integrity signal (pending local frames may
    /// be unreachable) and must be visible in device logs, never silent. Ids/counts only — no pixels, no keys.
    private static let log = Logger(subsystem: "camera.myclick", category: "pocket-store")

    init(directory: URL, keyProvider: StoreKeyProviding) throws {
        self.directory = directory
        self.storeKey = try keyProvider.storeKey()
        self.blobs = try EncryptedBlobStore(directory: directory)
        // The sidecar journal works off the DIRECTORY (one `<id>.meta.enc` per item), not a single hardcoded
        // `journal.enc` URL (ADR-0008).
        self.journal = PocketJournal(directory: directory, storeKey: storeKey)
        // One-time migration off any legacy monolithic `journal.enc` left by a pre-ADR-0008 build (idempotent +
        // crash-safe — see `migrateLegacyJournalIfPresent`). Runs on init so a fresh instance over an old store
        // sees sidecars immediately; `reconcile` (also run on launch) then prunes torn/orphan files.
        //
        // FAIL LOUD, with migration context (issue #532): a migration failure means an upgrading user's
        // pending local frames may be unreachable — a data-integrity event, not a benign one. `init` is
        // `throws` (every call site already uses `try` — the production path in `ViewfinderModel` catches it,
        // logs, and leaves the Light Table unavailable rather than crashing the camera), so the RIGHT posture
        // is to propagate. We log at `.fault` first so the failure is attributable to the migration step
        // specifically, then rethrow so the caller decides — never swallow it into an unmigrated store.
        do {
            try journal.migrateLegacyJournalIfPresent()
        } catch {
            Self.log.fault("EncryptedPocketStore: legacy journal migration failed on init; pending local frames may be unreachable: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// The thumbnail's longest-side cap in pixels (wave-lazy-render). Small enough that holding one per frame
    /// for a whole 800-photo table costs a few MB total — the strip plate never needs more than a few hundred
    /// px on screen — yet large enough that the strip plate reads crisply before the full render hydrates.
    static let thumbnailMaxDimension = 512

    /// Persist a captured frame as an undecided pocket item. Returns its id. The new capture lands at the END
    /// of the strip order (`displayOrder`, issue #153 item 2) so a fresh shot always appends, and a reopen
    /// restores the same order the user curated.
    ///
    /// O(1) ORDER (ADR-0008): the order is the capture TIMESTAMP (`now.timeIntervalSince1970`), NOT a scan of
    /// every existing record. The order space IS the `createdAt` timestamp space (`PocketOrder`), and successive
    /// captures have strictly increasing `now`, so timestamp-as-order appends each shot just past the last with
    /// no `journal.load()` — the whole point of the per-sidecar move (a burst no longer pays O(N) per write to
    /// compute the next order). Take-back splices stay within the existing range via midpoints below `now`
    /// (`PocketOrder.spliceOrder`), so they still slot between neighbours.
    ///
    /// THUMBNAIL AT PERSIST TIME (wave-lazy-render): a small downscale of the obscured render is encrypted to
    /// its own blob now, so `loadAll` can bring in thumbnails ONLY (never the full 12-megapixel render for every
    /// frame — the burst-crash leak). The full render is persisted too (for hydration + the full-res develop);
    /// it is simply not decoded into memory on load.
    ///
    /// ATOMICITY (ADR-0008 §Atomicity): the three blobs are written FIRST, then the sidecar LAST via
    /// `journal.upsert` — the sidecar is the COMMIT MARKER. A crash between the blob writes and the sidecar
    /// leaves orphan blobs (no sidecar) that `reconcile` deletes; the item is "present" only once its sidecar
    /// exists and references existing blobs.
    @discardableResult
    func putUndecided(original: CGImage, render: CGImage, faces: [FaceRecord],
                      mode: String? = nil, clickRefs: [UUID]? = nil,
                      styleToken: String? = nil,
                      depthPayload: Data? = nil) throws -> UUID {
        try putUndecidedWithReceipt(original: original, render: render, faces: faces,
                                    mode: mode, clickRefs: clickRefs, styleToken: styleToken,
                                    depthPayload: depthPayload).id
    }

    /// The capture/import hot path needs the exact metadata just committed to the sidecar so an already-open
    /// Light Table can append without a full reload and without re-inventing mode, Click refs, time, or order.
    /// The receipt is built from the same local values as `PocketRecord`, after the sidecar commit succeeds.
    func putUndecidedWithReceipt(original: CGImage, render: CGImage, faces: [FaceRecord],
                                 mode: String? = nil, clickRefs: [UUID]? = nil,
                                 styleToken: String? = nil,
                                 depthPayload: Data? = nil) throws -> PocketAppendReceipt {
        let id = UUID()
        let contentKey = SymmetricKey(size: .bits256)
        let originalName = "\(id).orig.enc"
        let renderName = "\(id).render.enc"
        let thumbName = "\(id).thumb.enc"
        // Blobs first (ADR-0008 §Atomicity) — the sidecar below is the commit marker.
        // ORIGINAL stored as high-quality JPEG, not PNG (burst persist-cost cut). The source is already the
        // camera's lossy capture, so a lossless PNG bought no fidelity while costing a slow 12 MP encode and a
        // ~10x-larger blob; q0.95 is visually lossless for re-review / develop. decode() is format-agnostic, so
        // legacy PNG originals still load unchanged.
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(original, quality: 0.95), with: contentKey),
                        name: originalName)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(render), with: contentKey),
                        name: renderName)
        let thumb = Self.thumbnail(of: render)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(thumb), with: contentKey),
                        name: thumbName)
        // Optional Mode A capture-depth (PROTOCOL §8.8). Validated before seal; invalid payload is
        // dropped loud (nil depthBlob) — never a clear write, never blocks the pocket item.
        var depthName: String? = nil
        if let depthPayload {
            if CaptureDepthMap.decode(depthPayload) != nil {
                depthName = "\(id).depth.enc"
                try blobs.write(try BlobCrypto.seal(depthPayload, with: contentKey), name: depthName!)
            } else {
                Self.log.error("pocket putUndecided: depthPayload failed CaptureDepthMap.decode — sealing without depth")
            }
        }
        let now = Date()
        // The capture timestamp IS the append order — O(1), no scan of existing records (ADR-0008).
        let order = now.timeIntervalSince1970
        let record = PocketRecord(
            id: id, state: .undecided, createdAt: now, decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: try BlobCrypto.wrap(contentKey, under: storeKey),
            originalBlob: originalName, renderBlob: renderName, thumbnailBlob: thumbName,
            faces: faces, displayOrder: order, mode: mode, clickRefs: clickRefs,
            styleToken: styleToken, depthBlob: depthName)
        try journal.upsert(record)     // commit marker, written LAST
        return PocketAppendReceipt(id: record.id, createdAt: record.createdAt,
                                   displayOrder: record.effectiveOrder, mode: record.mode,
                                   clickRefs: record.clickRefs ?? [], styleToken: record.styleToken)
    }

    /// Every item, decrypting only the SMALL THUMBNAIL for display (wave-lazy-render — never the full render,
    /// which is what accumulated to the burst crash), RETURNED IN STRIP ORDER (issue #153 item 2): sorted by
    /// `effectiveOrder` (the persisted `displayOrder`, or `createdAt` for legacy unkeyed records) so the surface
    /// mounts the strip exactly as the user last curated it. The resolved order is surfaced on each `PocketItem`
    /// so the session can splice without re-reading the disk. Read-only — legacy items keep their nil order key
    /// on disk until their FIRST order write (`setOrder`) migrates them lazily. A legacy record with no thumbnail
    /// blob has its thumbnail derived on the fly by downscaling the full render blob (paid once on load, not
    /// held); the full render is dropped immediately after the downscale.
    func loadAll() throws -> [PocketItem] {
        try journal.load()
            .sorted { $0.effectiveOrder < $1.effectiveOrder }
            .map { record in
                let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
                let thumbnail: CGImage
                if let thumbBlob = record.thumbnailBlob, blobs.exists(name: thumbBlob) {
                    thumbnail = try ImageCodec.decode(
                        try BlobCrypto.open(try blobs.read(name: thumbBlob), with: key))
                } else {
                    // Legacy item (no thumbnail blob): derive one from the full render this once. The full render
                    // is a local here and goes out of scope immediately — it is NOT held in memory per frame.
                    let render = try ImageCodec.decode(
                        try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
                    thumbnail = Self.thumbnail(of: render)
                }
                return PocketItem(id: record.id, thumbnail: thumbnail, state: record.state,
                                  createdAt: record.createdAt, faces: record.faces,
                                  displayOrder: record.effectiveOrder, clickRefs: record.clickRefs,
                                  mode: record.mode,
                                  styleToken: record.styleToken, dof: record.dof ?? false,
                                  hasDepth: record.depthBlob != nil,
                                  dofTier: record.dofTier,
                                  editOps: record.editOps ?? [])
            }
    }

    /// Decrypt an item's FULL-RES obscured render on demand (wave-lazy-render — the hydration load). Symmetric
    /// to `decryptOriginal`: the session calls this to bring a frame's full render into memory when it enters the
    /// inspect hydration window, and drops the in-memory copy when it leaves (the disk pocket still holds it, so
    /// dehydrate writes nothing). The render is the OBSCURED image (never the raw original — privacy / fail-
    /// closed). Throws loud if the blob is missing / the key is gone (e.g. a shred raced the load); the caller
    /// then shows the thumbnail placeholder, never the original.
    func decryptRender(_ id: UUID) throws -> CGImage {
        guard let record = try journal.loadOne(id) else {     // O(1) — one sidecar, not the whole table
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        return try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
    }

    /// A small thumbnail of `image` for the strip/table — longest side capped at `thumbnailMaxDimension`. Plain
    /// CoreGraphics so it runs off the main thread with no CIContext; a no-op (returns the input) if the image is
    /// already within the cap (e.g. a tiny test image). Used at persist time and to derive legacy thumbnails on
    /// load, and after a face-fix to regenerate the thumbnail from the new render.
    static func thumbnail(of image: CGImage) -> CGImage {
        let w = image.width, h = image.height
        let longest = max(w, h)
        guard longest > thumbnailMaxDimension else { return image }
        let scale = Double(thumbnailMaxDimension) / Double(longest)
        let tw = max(1, Int(Double(w) * scale)), th = max(1, Int(Double(h) * scale))
        guard let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: tw, height: th))
        return ctx.makeImage() ?? image
    }

    /// Persist a new strip-order key for an item (issue #153 item 2) — the take-back splice write. This is the
    /// lazy-migration point too: a legacy record whose `displayOrder` was nil gets a concrete key here, on its
    /// first order mutation. Privacy-inert: only the ordering metadata changes; the blobs and content key are
    /// untouched.
    func setOrder(_ id: UUID, _ order: Double) throws {
        guard var record = try journal.loadOne(id) else {     // O(1) — rewrite ONE sidecar, not the whole table
            throw StoreError.itemNotFound(id)
        }
        record.displayOrder = order
        try journal.upsert(record)
    }

    func stamp(_ id: UUID) throws { try setState(id, .stamped, decidedAt: Date()) }
    func unstamp(_ id: UUID) throws { try setState(id, .undecided, decidedAt: nil) }

    /// Crypto-shred: delete the item's SIDECAR (`<id>.meta.enc` — its wrapped content key goes with it), then
    /// delete the now-unrecoverable blob files (original, render, and the thumbnail). Removing the sidecar is the
    /// shred (ADR-0008): without the wrapped content key the blobs cannot be opened even before they are erased.
    func shred(_ id: UUID) throws {
        guard let record = try journal.loadOne(id) else {     // O(1) — read ONE sidecar to find its blob refs
            throw StoreError.itemNotFound(id)
        }
        try journal.remove(id)                                // delete the sidecar = drop the wrapped content key
        try blobs.delete(name: record.originalBlob)
        try blobs.delete(name: record.renderBlob)
        if let thumbBlob = record.thumbnailBlob { try blobs.delete(name: thumbBlob) }
        if let depthBlob = record.depthBlob { try blobs.delete(name: depthBlob) }
    }

    private func setState(_ id: UUID, _ state: PocketState, decidedAt: Date?) throws {
        guard var record = try journal.loadOne(id) else {     // O(1) — rewrite ONE sidecar
            throw StoreError.itemNotFound(id)
        }
        record.state = state
        record.decidedAt = decidedAt
        try journal.upsert(record)
    }

    /// Replace an item's cached render and face metadata after a manual face-fix. The original is unchanged; the
    /// render is re-encrypted under the same content key, and the THUMBNAIL is regenerated from the new render so
    /// the strip plate reflects the fix even when the frame is dehydrated (wave-lazy-render). A legacy record
    /// with no thumbnail blob gains one here (lazy migration on its first face-fix write).
    func update(_ id: UUID, render: CGImage, faces: [FaceRecord], styleToken: String? = nil,
                dof: Bool? = nil, dofTier: String? = nil, editOps: [EditOp]? = nil) throws {
        guard var record = try journal.loadOne(id) else {     // O(1) — rewrite ONE sidecar
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(render), with: key), name: record.renderBlob)
        let thumbName = record.thumbnailBlob ?? "\(id).thumb.enc"
        let thumb = Self.thumbnail(of: render)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(thumb), with: key), name: thumbName)
        record.thumbnailBlob = thumbName
        record.faces = faces
        if let styleToken { record.styleToken = styleToken }   // nil = leave the recorded style unchanged
        if let dof {
            record.dof = dof                        // nil arg = leave the recorded option unchanged
            if !dof { record.dofTier = nil }        // DoF off clears tier
        }
        if let dofTier { record.dofTier = dofTier } // explicit tier from depth-guided / seg render
        if let editOps { record.editOps = editOps.isEmpty ? nil : editOps }  // empty -> omit (legacy-shaped)
        try journal.upsert(record)
    }

    /// Persist ONLY the durable edit op-list (ADR-0035) — a single O(1) sidecar rewrite; blobs untouched.
    /// Pass an empty list to clear (burn / develop collapse). nil-shaped on disk when empty so legacy
    /// readers that ignore unknown keys stay happy and new readers see "no history".
    func updateEditOps(_ id: UUID, editOps: [EditOp]) throws {
        guard var record = try journal.loadOne(id) else {
            throw StoreError.itemNotFound(id)
        }
        record.editOps = editOps.isEmpty ? nil : editOps
        try journal.upsert(record)
    }

    /// Replace ONLY an item's face metadata — a single O(1) sidecar rewrite; the render, thumbnail, and
    /// original blobs are untouched (no image re-encode). This is the IDENTITY-HEAL write (build-1518 lens
    /// ledger fix, `FaceIdentityHydration`): filling a recognised face's missing `personID` changes which
    /// faces the publish/distribute path may keep clear, but not a pixel of the reviewed render — so the
    /// pixels-rewriting `update(_:render:faces:styleToken:)` above would be pure waste here. The sidecar is
    /// the metadata commit marker (ADR-0008), so this write is exactly as atomic as any other face persist.
    func updateFaces(_ id: UUID, faces: [FaceRecord]) throws {
        guard var record = try journal.loadOne(id) else {     // O(1) — rewrite ONE sidecar
            throw StoreError.itemNotFound(id)
        }
        record.faces = faces
        try journal.upsert(record)
    }

    /// Decrypt a reviewed item into the OBSCURED render JPEG + its face set, for STREAMING publish — WITHOUT
    /// saving to Photos and WITHOUT shredding. This is the read the Streaming seal path needs: it returns the
    /// already-obscured shared-copy bytes (strangers/hidden faces already blurred at review) so `StreamCrypto`
    /// can seal them, alongside the `[FaceRecord]` subject set the face-region sidecar + the shared-copy mask
    /// are built from. It reuses the EXACT decrypt path `commit`/`decryptRender` use (unwrap the content key
    /// under the store key, open the render blob), then re-encodes the CGImage to JPEG via `ImageCodec` so the
    /// caller gets `Data`, not a CGImage. Throws loud (`itemNotFound` / crypto / codec) — never a silent blank.
    ///
    /// It does NOT mutate the pocket: no state change, no shred, no Photos write. Develop (the leak boundary)
    /// stays a separate, explicitly-gated act — this is the opposite, an on-device read that produces bytes to
    /// hand to the E2EE streaming pipeline, never to Apple Photos.
    func sealableReviewedCopy(for id: UUID) throws -> (jpeg: Data, faces: [FaceRecord], styleToken: String?, dof: Bool) {
        guard let record = try journal.loadOne(id) else {     // O(1) — one sidecar
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let render = try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
        let jpeg = try ImageCodec.encodeJPEG(render)
        // Surface the frame's persisted style so the seal-time consent re-blur renders in the SAME texture the
        // reviewed copy used (Obscure Styles v2, spec section 7.3 corollary). Nil = a legacy record with no
        // recorded style; the seal caller falls back to the app-default style, never Gaussian (fail-closed).
        // `dof` marks the reviewed render as softened, so the seal-time re-blur picks the WHOLE-BODY region
        // policy under DoF (matching the on-screen lens — see `ObscureRegionPolicy`).
        return (jpeg, record.faces, record.styleToken, record.dof ?? false)
    }

    /// Decrypt an item's original on demand (for re-review / manual face-fix).
    func decryptOriginal(_ id: UUID) throws -> CGImage {
        guard let record = try journal.loadOne(id) else {     // O(1) — one sidecar
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        return try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.originalBlob), with: key))
    }

    /// Decrypt the optional Mode A capture-depth map. Returns nil when absent, undecryptable, or
    /// invalid (fail closed → segmentation DoF). Never throws for "no depth" — only for a missing item.
    func decryptDepthMap(_ id: UUID) throws -> CaptureDepthMap? {
        guard let record = try journal.loadOne(id) else {
            throw StoreError.itemNotFound(id)
        }
        guard let depthBlob = record.depthBlob, blobs.exists(name: depthBlob) else { return nil }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let payload = try BlobCrypto.open(try blobs.read(name: depthBlob), with: key)
        guard let map = CaptureDepthMap.decode(payload) else {
            Self.log.error("pocket decryptDepthMap: blob present but decode failed for \(id.uuidString, privacy: .public)")
            return nil
        }
        return map
    }

    /// Switch off the Light Table: write each stamped item's render to Photos and crypto-shred its original;
    /// leave undecided items in place. Enumerates all sidecars (`journal.load`), then journals per item — the
    /// per-item saved-to-Photos flag is persisted to that item's OWN sidecar (`upsert`) BEFORE the shred, so an
    /// interrupted commit re-running on the next launch neither saves a photo twice nor loses one (ADR-0008
    /// §Atomicity — the same per-item journaling, now one file each instead of a shared journal).
    func commit(using saver: PhotoSaving) async throws {
        for record in try journal.load() where record.state == .stamped {
            if !record.savedToPhotos {
                let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
                let render = try ImageCodec.decode(
                    try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
                // Build the identity-free provenance stamp from the FULL record (mode + Click ids persisted by
                // the seal caller; kept/obscured RECOMPUTED here from the final face set — nothing extra stored).
                let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
                let stamp = ProvenanceStamp.from(record: record, appVersion: appVersion)
                try await saver.save(render, stamp: stamp)
                var updated = record
                updated.savedToPhotos = true
                try journal.upsert(updated)     // persist "saved" to this item's sidecar BEFORE shredding
            }
            try shred(record.id)
        }
    }

    /// Save ONE item's obscured render to Apple Photos — the §13 My Photos band of the Publish gesture (the
    /// rename of the old "Develop"-to-Photos action; there is no "develop" verb any more). This is the LEAK
    /// BOUNDARY: writing to Apple Photos can reach iCloud and cannot be taken back, so the caller (the band
    /// rack) inherits the table's irreversible-write discipline. Unlike `commit`, this saves a SINGLE item and
    /// does NOT crypto-shred it — the photo stays on the Light Table (you may also Publish it into a Click).
    /// The identity-free provenance stamp is built from the full record exactly as `commit` does (ADR-0014).
    /// Idempotent: an already-saved item is a no-op (its sidecar's `savedToPhotos` is set). Fail-loud (throws).
    func saveOneToPhotos(_ id: UUID, using saver: PhotoSaving) async throws {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard !record.savedToPhotos else { return }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let render = try ImageCodec.decode(
            try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
        let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
        let stamp = ProvenanceStamp.from(record: record, appVersion: appVersion)
        try await saver.save(render, stamp: stamp)
        var updated = record
        updated.savedToPhotos = true
        try journal.upsert(updated)     // persist "saved" so a re-flick into My Photos is idempotent
    }

    /// Verify the pocket on launch (ADR-0008 §Reconcile): enumerate the SIDECARS, drop any whose blobs vanished
    /// (a torn write), and delete orphan blob files with no sidecar. The pocket persists — it is not emptied.
    /// Sidecar-driven instead of journal-driven, but the same reconcile: torn writes and orphans heal
    /// per item, no global lock.
    func reconcile() throws {
        // Migration is idempotent and crash-safe; re-running it here too means a launch that calls reconcile
        // without re-init (or after a torn init) still retires any legacy journal (ADR-0008 §Migration).
        try journal.migrateLegacyJournalIfPresent()

        let records = try journal.load()
        var kept: [PocketRecord] = []
        for record in records {
            // The original + render blobs are load-bearing (the original is needed to re-review, the render to
            // develop + hydrate); a record missing either is a torn write and is dropped — delete its blobs AND
            // its sidecar (ADR-0008). The thumbnail blob is NOT load-bearing — a legacy or thumbnail-lost record
            // re-derives its thumbnail from the render on load — so its absence does not drop the record.
            if blobs.exists(name: record.originalBlob) && blobs.exists(name: record.renderBlob) {
                kept.append(record)
            } else {
                try blobs.delete(name: record.originalBlob)
                try blobs.delete(name: record.renderBlob)
                if let thumbBlob = record.thumbnailBlob { try blobs.delete(name: thumbBlob) }
                if let depthBlob = record.depthBlob { try blobs.delete(name: depthBlob) }
                try journal.remove(record.id)     // drop the dangling sidecar
            }
        }

        // Orphan blobs: any `*.enc` that is NOT a metadata sidecar (`*.meta.enc`) and is referenced by no kept
        // record — a torn write that wrote blobs but never its commit-marker sidecar (ADR-0008 §Atomicity).
        let referenced = Set(kept.flatMap {
            [$0.originalBlob, $0.renderBlob]
                + ($0.thumbnailBlob.map { [$0] } ?? [])
                + ($0.depthBlob.map { [$0] } ?? [])
        })
        // Log, don't silently swallow (issue #554): a `try?` here turned a `contentsOfDirectory` failure
        // (transient I/O, a permission change, the directory momentarily unavailable) into a zero-iteration
        // sweep with no signal, so torn-write blobs accumulated across every subsequent launch unnoticed.
        // reconcile is a best-effort launch sweep, so we do NOT throw (that would block launch); we surface
        // the skip in the log so it is visible instead of invisible.
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            for name in names where name.hasSuffix(".enc")
                && !name.hasSuffix(PocketJournal.sidecarSuffix)
                && !referenced.contains(name) {
                try blobs.delete(name: name)
            }
        } catch {
            Self.log.error("pocket reconcile: orphan-blob sweep skipped, contentsOfDirectory failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Undecided items older than `age` seconds. The bounded-with-a-nudge prompt is
    /// the UI's to raise; the store never deletes on its own.
    func staleItems(olderThan age: TimeInterval, now: Date = Date()) throws -> [PocketItem] {
        let cutoff = now.addingTimeInterval(-age)
        let staleIDs = Set(try journal.load()
            .filter { $0.state == .undecided && $0.createdAt < cutoff }
            .map(\.id))
        return try loadAll().filter { staleIDs.contains($0.id) }
    }
}

/// Exact non-pixel metadata returned only after a new pocket sidecar commits. The open Light Table consumes
/// this receipt immediately, avoiding both a full reload and a second, guessed reconstruction of record truth.
struct PocketAppendReceipt: Sendable {
    let id: UUID
    let createdAt: Date
    let displayOrder: Double
    let mode: String?
    let clickRefs: [UUID]
    let styleToken: String?
}

/// A pocket item as the UI consumes it: the decrypted SMALL THUMBNAIL for display (wave-lazy-render — never the
/// full render, which is hydrated on demand via `decryptRender`), plus the metadata needed to re-review. The
/// original AND the full render are decrypted on demand, never eagerly. `displayOrder` is the resolved
/// strip-order key (issue #153 item 2) — the persisted value or the legacy `createdAt` fallback — so the session
/// sorts and splices without re-reading the journal.
struct PocketItem: Identifiable {
    let id: UUID
    let thumbnail: CGImage
    let state: PocketState
    let createdAt: Date
    let faces: [FaceRecord]
    var displayOrder: Double
    /// The opaque Click ids that gave this capture its recognition context (the provenance stamp's set,
    /// ADR-0014). Surfaced from the per-item sidecar's `clickRefs` so the Light Table's Publish band rack
    /// knows which Clicks this photo may be published into — the SAME "publish only to contributing Clicks,
    /// never auto-fan" rule the streaming model enforces at the gesture. nil/empty for a legacy or a
    /// zero-Click (solo / Normal-Mode) capture, which is publishable only to the My Photos band.
    var clickRefs: [UUID]? = nil
    /// The persisted capture/import mode, surfaced only for the local Light Table provenance presentation.
    /// Nil remains honest for legacy sidecars.
    var mode: String? = nil
    /// The obscure-style token the persisted render is in (nil = pre-styles legacy), surfaced from
    /// the sidecar so the Light Table session can seed its per-photo style map across relaunches.
    var styleToken: String? = nil
    /// Whether the persisted render carries the DEPTH-OF-FIELD option (nil-safe surfaced from the
    /// sidecar's `dof`), so the session seeds its per-photo DoF set across relaunches.
    var dof: Bool = false
    /// Whether a Mode A capture-depth blob is named on the sidecar (presence only — decrypt separately).
    var hasDepth: Bool = false
    /// Provenance DoF tier token when DoF is on (`"depth"` / `"seg"`); nil when off or pre-tier.
    var dofTier: String? = nil
    /// The durable pre-develop edit op-list (ADR-0035 / PROTOCOL §8.9), surfaced from the sidecar so
    /// the session restores undo depth across relaunches. Empty for legacy / pre-stack records.
    var editOps: [EditOp] = []
}
