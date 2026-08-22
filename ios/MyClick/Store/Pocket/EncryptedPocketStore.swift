import Foundation
import NotificationCryptoKit
import CryptoKit
import CoreGraphics
import CoreMedia
import AVFoundation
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
                                  editOps: record.editOps ?? [],
                                  isVideo: record.originalVideoBlob != nil,
                                  videoTracks: record.videoTracks,
                                  isLivePhoto: record.isLivePhoto == true,
                                  keyPhotoTimeSeconds: record.keyPhotoTimeSeconds,
                                  keyPhotoIsFullResShutter: record.keyPhotoIsFullResShutter ?? true,
                                  renderFailure: record.renderFailure,
                                  renderFailureRepeats: record.renderFailureRepeats ?? 0,
                                  reRenderOwed: record.reRenderOwed == true)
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

    /// Every blob name a record references, for reconcile's delete + orphan-reference sets. Includes the video
    /// movie blobs (video/Live-Photo spine) so the orphan sweep never deletes a kept item's sealed movies. The
    /// still `originalBlob`/`renderBlob` names are always included (harmless for a video where `originalBlob` is
    /// a phantom name that is never a file — a name in the reference set with no backing file is a no-op).
    private static func blobNames(of record: PocketRecord) -> [String] {
        var names = [record.originalBlob, record.renderBlob]
        if let thumb = record.thumbnailBlob { names.append(thumb) }
        if let depth = record.depthBlob { names.append(depth) }
        if let originalVideo = record.originalVideoBlob { names.append(originalVideo) }
        if let renderVideo = record.renderVideoBlob { names.append(renderVideo) }
        return names
    }

    /// Whether a record's LOAD-BEARING blobs are all present (reconcile keep-rule). STILL: original + render
    /// images. VIDEO (`originalVideoBlob != nil`): the original movie must exist; a `.rendering` item needs only
    /// that (render not yet produced), a rendered item additionally needs its render movie + render poster.
    private static func isIntact(_ record: PocketRecord, blobs: EncryptedBlobStore) -> Bool {
        if let originalVideo = record.originalVideoBlob {
            guard blobs.exists(name: originalVideo) else { return false }
            if record.state == .rendering { return true }
            guard let renderVideo = record.renderVideoBlob, blobs.exists(name: renderVideo) else { return false }
            return blobs.exists(name: record.renderBlob)
        }
        return blobs.exists(name: record.originalBlob) && blobs.exists(name: record.renderBlob)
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
        // One auditable deletion set covers still, depth, and both movie blobs. `blobNames` may include phantom
        // still names for video records; `delete` is idempotent when those files were never materialised.
        for name in Self.blobNames(of: record) { try blobs.delete(name: name) }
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

    /// Reviewed obscured rendition selected for a Stream publish. Stills carry style/DoF so seal-time
    /// consent re-blur matches the reviewed texture. Videos carry the rendered MOVIE (never the poster) plus
    /// the track timeline needed for recipient consent re-mask. Live Photos (§11.2.3) carry BOTH halves — the
    /// obscured key still AND the obscured paired movie — plus the pairing facts (`output_content_identifier`
    /// + `still_image_time`) the seal builds one atomic `live` aggregate from. The still additionally carries
    /// its style/DoF for the same seal-time consent re-blur the `.image` case gets. PROTOCOL §11.2.1 admits
    /// capped whole-file video; §11.2.3 admits the Live pair, both-or-nothing (no still-only / movie-only).
    enum SealableReviewedCopy {
        case image(jpeg: Data, faces: [FaceRecord], styleToken: String?, dof: Bool)
        case video(movie: Data, faces: [FaceRecord], timeline: VideoTrackTimeline)
        case live(still: Data, movie: Data, faces: [FaceRecord], timeline: VideoTrackTimeline,
                  contentIdentifier: UUID, stillImageTimescale: UInt32, stillImageTimeValue: UInt64,
                  styleToken: String?, dof: Bool)
    }

    /// PROTOCOL §11.2.1 pinned provisional video encoded-byte ceiling (founder-approved 2026-07-11).
    static let maxStreamVideoEncodedBytes = 16_777_216

    /// Decrypt the reviewed, obscured rendition for Stream without changing state or shredding.
    func sealableReviewedCopy(for id: UUID) throws -> SealableReviewedCopy {
        guard let record = try journal.loadOne(id) else {     // O(1) — one sidecar
            throw StoreError.itemNotFound(id)
        }
        // A9x — THE LEAK BOUNDARY. A clip owing a rule catch-up still has its OLD render on disk; that
        // is the picture the tightening exists to correct, and out is a one-way door. Keyed on
        // `reRenderOwed`, NEVER on the epoch stamp: a legacy clip with no sealed timeline is never
        // stamped at all, so an epoch-keyed gate would lock every legacy clip out forever.
        guard record.reRenderOwed != true else { throw StoreError.renderCatchUpInFlight(id) }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        // LIVE PHOTO (§11.2.3): one atomic aggregate carrying BOTH obscured halves + the pairing facts — never
        // a still-only / movie-only downgrade. Checked BEFORE the plain-video branch (a Live also has a render
        // movie). An incomplete pair (render movie not yet produced, no timeline, or the obscured key still
        // missing) fails CLOSED with the Live-specific error — honest, not the video block. Both halves ride ONE
        // pinned envelope budget; over-budget is rejected fail-closed (never downgraded).
        if record.isLivePhoto == true {
            guard let videoBlob = record.renderVideoBlob else {
                throw StoreError.streamLiveAggregateIncomplete(id)      // render movie not produced yet
            }
            guard let timeline = record.videoTracks else {
                throw StoreError.streamLiveAggregateIncomplete(id)      // no per-track consent map to re-mask
            }
            guard blobs.exists(name: record.renderBlob) else {
                throw StoreError.streamLiveAggregateIncomplete(id)      // obscured key still missing
            }
            let movie = try BlobCrypto.open(try blobs.read(name: videoBlob), with: key)
            // The obscured KEY STILL — the SAME resolution develop's default uses: the full-res obscured shutter
            // poster the render worker sealed into `renderBlob` (never the sealed original shutter). The user's
            // key-photo scrub pick is honoured as the `still_image_time` marker below (Apple parity), while the
            // still bytes stay the full-res poster so the recipient's Live Photo shows the crisp key still.
            let stillImage = try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
            let stillJPEG = try ImageCodec.encodeJPEG(stillImage)
            // ONE pinned envelope budget for the pair (§11.2.3). Fail-closed, never a downgrade to fit.
            guard stillJPEG.count + movie.count <= StreamEnvelopeCrypto.maxPayloadCiphertext else {
                throw StoreError.streamLiveAggregateOverBudget(id)
            }
            // `output_content_identifier`: reuse the item's minted-at-capture id (lowercase UUIDv4); a fresh one
            // if somehow absent. `still_image_time`: the loupe key-photo pick on the obscured render movie (nil =
            // the default full-res shutter at t=0). Non-negative CMTime, positive timescale (the wire requires >=1).
            let contentIdentifier = record.livePhotoContentIdentifier
                .flatMap(UUID.init(uuidString:)) ?? UUID()
            let stillImageTimescale: UInt32
            let stillImageTimeValue: UInt64
            if let seconds = record.keyPhotoTimeSeconds {
                let t = CMTime(seconds: seconds, preferredTimescale: 600)
                stillImageTimescale = UInt32(t.timescale > 0 ? t.timescale : 600)
                stillImageTimeValue = UInt64(max(t.value, 0))
            } else {
                stillImageTimescale = 600
                stillImageTimeValue = 0
            }
            return .live(still: stillJPEG, movie: movie, faces: record.faces, timeline: timeline,
                         contentIdentifier: contentIdentifier,
                         stillImageTimescale: stillImageTimescale, stillImageTimeValue: stillImageTimeValue,
                         styleToken: record.styleToken, dof: record.dof ?? false)
        }
        if let videoBlob = record.renderVideoBlob {
            guard let timeline = record.videoTracks else {
                throw StoreError.blobMissing("\(id).video-timeline")
            }
            let movie = try BlobCrypto.open(try blobs.read(name: videoBlob), with: key)
            // Byte ceiling here; full §11.2.1 duration/frame/resolution/codec caps are enforced at
            // seal time via `StreamVideoWire.measureAndValidate` before K_blob mint.
            guard movie.count >= 1, movie.count <= Self.maxStreamVideoEncodedBytes else {
                throw StoreError.streamVideoPublicationBlocked(id)
            }
            return .video(movie: movie, faces: record.faces, timeline: timeline)
        }
        // Unrendered / original-only video cannot publish (no poster escape hatch).
        if record.originalVideoBlob != nil {
            throw StoreError.streamVideoPublicationBlocked(id)
        }
        let render = try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
        let jpeg = try ImageCodec.encodeJPEG(render)
        // Surface the frame's persisted style so the seal-time consent re-blur renders in the SAME texture the
        // reviewed copy used (Obscure Styles v2, spec section 7.3 corollary). Nil = a legacy record with no
        // recorded style; the seal caller falls back to the app-default style, never Gaussian (fail-closed).
        // `dof` marks the reviewed render as softened, so the seal-time re-blur picks the WHOLE-BODY region
        // policy under DoF (matching the on-screen lens — see `ObscureRegionPolicy`).
        return .image(jpeg: jpeg, faces: record.faces, styleToken: record.styleToken, dof: record.dof ?? false)
    }

    /// The BASE provenance stamp for a pocket item, assembled from its record EXACTLY as the develop path does
    /// (`ProvenanceStamp.from`) — the SAME identity-free token the photographer's own developed copy carries
    /// (mode, style, kept/obscured/removed counts, timestamp, DoF, app version). The Stream publish seam seals
    /// this INSIDE the group-key-encrypted payload (ADR-0040 §2.4) so the accountable photographer's stamp
    /// rides the file; the single-target-Click scoping and the photographer's account email are applied by the
    /// caller at the seal boundary (`ProvenanceStamp.forPublishedStreamCopy`) — the record stores no PII at
    /// rest. `appVersion` is the PUBLISHER's build, in the same format the commit/develop seam stamps. O(1) —
    /// one sidecar read; no blob decrypt.
    func baseProvenanceStamp(for id: UUID) throws -> ProvenanceStamp {
        guard let record = try journal.loadOne(id) else {     // O(1) — one sidecar
            throw StoreError.itemNotFound(id)
        }
        let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
        return ProvenanceStamp.from(record: record, appVersion: appVersion)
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

    // MARK: - Video pocket items (video / Live-Photo spine, Stage A)

    /// Persist a VIDEO capture as a `.rendering` pocket item — the unobscured original MOVIE is sealed now, the
    /// obscured render movie is produced later (via `setVideoRender`). Returns its id. Mirrors `putUndecided`,
    /// but the load-bearing blob is the MOVIE (`<id>.origvid.enc`), not a still. The `placeholderThumbnail` is a
    /// CONTENT-FREE tile (never a scene frame) shown while the render is in flight — no unobscured pixels reach
    /// the strip. The `originalBlob`/`renderBlob` names are the item's canonical still names: `renderBlob`
    /// (the obscured poster) materialises in `setVideoRender`; `originalBlob` never materialises for a video (the
    /// unobscured source is the movie), it is only a stable name so the record shape matches a still's.
    ///
    /// LIVE PHOTO (#669): pass `isLivePhoto: true` (and optionally a full-res shutter still sealed later via
    /// `setLivePhotoShutterStill`). Develop then re-pairs obscured still + movie instead of writing a plain video.
    ///
    /// PRIVACY: the original movie exists ONLY as sealed ciphertext (`BlobCrypto.seal` under the fresh per-item
    /// content key, `NSFileProtectionComplete` + excluded-from-backup via `EncryptedBlobStore`), never developed
    /// to Apple Photos, and destroyed with the item on crypto-shred. ATOMICITY (ADR-0008): blobs first, sidecar
    /// (the commit marker) LAST — a crash before the sidecar leaves orphan blobs that `reconcile` deletes.
    @discardableResult
    ///
    /// `captureGeometry` is the upright + crop + quality-ceiling the RENDER owes this movie, sealed alongside it
    /// (see `PocketRecord.captureGeometry`). The capture path supplies the value the recorder froze at the
    /// shutter; it is never re-read here, because a second read a second later is a read across a device rotation.
    /// It defaults to nil only so store-level tests that never render can keep their call sites — a real capture
    /// always states it, and `VideoRenderWorker.renderOne` refuses a video item that does not.
    func putRenderingVideo(originalMovie: Data, placeholderThumbnail: CGImage,
                           mode: String? = nil, clickRefs: [UUID]? = nil,
                           isLivePhoto: Bool = false,
                           captureGeometry: CaptureGeometry? = nil) throws -> UUID {
        let id = UUID()
        let contentKey = SymmetricKey(size: .bits256)
        let originalVideoName = "\(id).origvid.enc"
        let thumbName = "\(id).thumb.enc"
        // Blobs first (ADR-0008 §Atomicity) — the sidecar below is the commit marker. The original movie bytes
        // are opaque to the store: sealed as-is, never transcoded, never inspected.
        try blobs.write(try BlobCrypto.seal(originalMovie, with: contentKey), name: originalVideoName)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(placeholderThumbnail), with: contentKey),
                        name: thumbName)
        let now = Date()
        let order = now.timeIntervalSince1970
        let record = PocketRecord(
            id: id, state: .rendering, createdAt: now, decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: try BlobCrypto.wrap(contentKey, under: storeKey),
            originalBlob: "\(id).orig.enc",       // phantom for a video (unobscured source is the movie); never written
            renderBlob: "\(id).render.enc",       // obscured poster / Live key still — materialised by setVideoRender
            thumbnailBlob: thumbName,
            faces: [], displayOrder: order, mode: mode, clickRefs: clickRefs,
            originalVideoBlob: originalVideoName, renderVideoBlob: nil,   // no render movie yet
            isLivePhoto: isLivePhoto ? true : nil,
            livePhotoContentIdentifier: isLivePhoto ? UUID().uuidString : nil,
            keyPhotoIsFullResShutter: isLivePhoto ? true : nil,
            captureGeometry: captureGeometry)
        try journal.upsert(record)                // commit marker, written LAST
        return id
    }

    /// Seal the full-resolution UNOBSCURED shutter still for a Live Photo item (#669 / PROTOCOL §8.18).
    /// Stored as the item's `originalBlob` (still path) under the SAME per-item content key as the movie.
    /// The render worker obscures it into the key still when `keyPhotoIsFullResShutter` is true. Fail-loud if
    /// the item is not a Live Photo.
    func setLivePhotoShutterStill(id: UUID, shutterStill: CGImage) throws {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard record.isLivePhoto == true else { throw StoreError.itemNotFound(id) }  // fail loud: not a Live item
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(shutterStill), with: key),
                        name: record.originalBlob)
        try journal.upsert(record)
    }

    /// Persist a loupe key-photo pick (#669 / D15). `timeSeconds` is on the OBSCURED render movie timeline.
    /// A non-nil time means the key still is a movie-resolution frame (Apple parity); nil restores the
    /// default full-res shutter still when one exists.
    func setKeyPhoto(id: UUID, timeSeconds: Double?) throws {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard record.isLivePhoto == true else { throw StoreError.itemNotFound(id) }
        record.keyPhotoTimeSeconds = timeSeconds
        // Default (nil time) prefers the full-res shutter still; a scrub pick is always movie-res.
        record.keyPhotoIsFullResShutter = (timeSeconds == nil)
        try journal.upsert(record)
    }

    /// Replace the Pass-1 timeline after a loupe correction / Show-anyway (#669) so the next re-render
    /// honours editorial reveals and identity teaches. Fail-loud if the item is not a rendered video.
    func setVideoTracks(id: UUID, timeline: VideoTrackTimeline) throws {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard record.originalVideoBlob != nil else { throw StoreError.itemNotFound(id) }
        record.videoTracks = timeline
        try journal.upsert(record)
    }

    /// Read the Pass-1 track timeline for a video item (#669 re-render path). Nil when absent (legacy /
    /// still / first-time render). Fail-loud if the id is unknown.
    func videoTracks(for id: UUID) throws -> VideoTrackTimeline? {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        return record.videoTracks
    }

    /// EVERY sealed Pass-1 timeline in the pocket, oldest first — the input to the dev-only sweep-cadence
    /// replay (`VideoSweepCadenceDump`), and the ONLY reason this method exists.
    ///
    /// Its one non-test caller is `#if DEBUG && MYCLICK_DEVELOPER`, so in Release and in ReleaseDev (the
    /// dev-TestFlight config) nothing in the app calls this at all. The method itself stays ungated: it is an
    /// ordinary read on the store, and gating it would put a `#if` between the tests and the thing they prove.
    ///
    /// READ-ONLY AND METADATA-ONLY. It decrypts the small per-item sidecars (`<id>.meta.enc`) and nothing
    /// else: no original, no render, not even a thumbnail. That is why it does not simply call `loadAll`,
    /// which decodes a thumbnail image per item — a cost, and a decryption, that a numbers-only diagnostic
    /// has no business paying. It writes nothing and mutates nothing.
    ///
    /// Items with NO timeline (every still, a legacy clip, a clip whose Pass 1 has not finished) are absent
    /// from the result rather than present with a nil, so a caller counts only clips it can actually replay.
    func sealedVideoTimelines() throws -> [(id: UUID, createdAt: Date, timeline: VideoTrackTimeline)] {
        try journal.load()
            .compactMap { record in
                record.videoTracks.map { (id: record.id, createdAt: record.createdAt, timeline: $0) }
            }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// A69/A13 — WRITE DOWN THE RENDER FAILURE THIS CLIP JUST ENDED ON, and say whether it is now terminal.
    ///
    /// Returns the repeat count AFTER this failure: 1 for a first (or newly-different) failure, 2+ when the SAME
    /// reason has now come back. Two the same way is what makes a failure terminal — see `PocketRecord`
    /// `.renderFailure` for the argument.
    ///
    /// The caller gets the count rather than a Bool because the count is the durable fact and "terminal" is a
    /// reading of it; a caller that wanted a different cut-off should not have to re-derive the history.
    @discardableResult
    func recordRenderFailure(id: UUID, reason: String, signature: String) throws -> Int {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        // COMPARED ON THE SIGNATURE, NEVER ON THE REASON. Two identical attempts produce different reason
        // strings — a bridged `NSError` prints pointer addresses for its userInfo — so comparing reasons counted
        // no repeats at all and left every deterministically-broken clip retryable forever.
        let repeats = (record.renderFailureSignature == signature) ? ((record.renderFailureRepeats ?? 1) + 1) : 1
        record.renderFailure = reason
        record.renderFailureSignature = signature
        record.renderFailureRepeats = repeats
        // A91 — a recorded failure ENDS any journaled re-development ask: the launch drain must not re-run
        // what just failed (the A69/A13 rule — the way back is the photographer's Retry), and "Keep this
        // version" must not leave a stale ask behind to re-render a clip the photographer chose to keep.
        record.reRenderOwed = nil
        try journal.upsert(record)
        return repeats
    }

    /// A91 — JOURNAL AN OWED RE-DEVELOPMENT ASK for a developed video item (`PocketRecord.reRenderOwed`), so a
    /// process death between the ask and its render landing cannot silently forget it. Written by the session's
    /// `renderAgain` the moment the ask is accepted; cleared by `setVideoRender` (landed) and
    /// `recordRenderFailure` (ended in a recorded failure). Fail-loud on an unknown id or a non-video item —
    /// an ask journaled against something the re-render path cannot serve would resurrect as a broken drain.
    func setReRenderOwed(id: UUID) throws {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard record.originalVideoBlob != nil else { throw StoreError.itemNotFound(id) }
        record.reRenderOwed = true
        try journal.upsert(record)
    }

    /// A89 — what one launch reconcile did, so the caller can log it and a test can assert on it rather than
    /// on the journal's insides.
    struct RuleEpochReconcile: Equatable {
        /// Developed clips the current rule would render differently, journaled as owed. These flow into the
        /// EXISTING A91 drain (`LightTableSession.reRendersOwedOnLaunch`) — A89 decides who is owed a
        /// re-development; A91 already knows how to deliver one.
        var enqueued: [UUID] = []
        /// Stale-stamped clips proven untouched by the current rule and re-stamped without re-rendering.
        var confirmedUnchanged: [UUID] = []
        /// Developed clips carrying no sealed Pass-1 timeline, so there is nothing to evaluate and nothing a
        /// re-render could replay. Left exactly as they are — NOT stamped, so a later build that can read them
        /// still gets its chance. Counted rather than silently dropped.
        var unevaluable: [UUID] = []
    }

    /// A89 — RE-ENQUEUE ONLY THE CLIPS A RULE CHANGE WOULD ACTUALLY CHANGE.
    ///
    /// NOT once at launch, whatever this line used to say. The only caller is
    /// `LightTableSession.loadFramesFromStore`, whose own header says in capitals that it runs on every
    /// open and deliberately so, and `RuleEpochReconcileTests.test_reconcile_isIdempotent` pins that.
    /// What IS launch-only is the drain that acts on the marks — `ViewfinderModel`'s init task hands
    /// `reRendersOwedOnLaunch` to the render worker once per launch. Marking and rendering have
    /// different triggers; conflating them is what put a false claim in the Help contract.
    ///
    /// The defect: a verdict rule ships, and every clip already developed keeps its old pixels forever, because
    /// nothing re-examines a finished render. The naive repair — re-develop everything — costs four to five
    /// minutes per ten-second clip and is unusable on a real strip.
    ///
    /// SO THE SELECTOR IS THE CLIP'S OWN SEALED RECORD, ASKED WITH TODAY'S RULE. `clearanceStats` walks the
    /// sealed timeline and reports what the current floor and bridge decide on it: any demotion or any bridged
    /// observation means the rule reaches this clip's pixels somewhere, so it must be re-developed; both zero
    /// means the rule cannot move a single frame of it, whatever its dials say, so re-rendering it would burn
    /// minutes to produce identical bytes. On Carl's strip that is about two clips out of ten.
    ///
    /// COSTS NO DECRYPTION. Every field read here is journal sidecar metadata — the timeline, the stamp, the
    /// state — so a full strip reconciles without opening one sealed blob or touching a content key.
    ///
    /// A CLIP WITH A RECORDED FAILURE IS LEFT ALONE (A69/A13). An automatic re-run of something that already
    /// failed is the loop that rule exists to stop; the way back is the photographer's Retry.
    @discardableResult
    func reconcileRuleEpoch() throws -> RuleEpochReconcile {
        let current = VideoVerdictRuleEpoch.current
        var result = RuleEpochReconcile()
        for var record in try journal.load() {
            // Developed video only. A `.rendering` clip has no render to be stale — the FIRST-render drain owns
            // it, and its render will stamp the current epoch when it lands.
            guard record.originalVideoBlob != nil, record.renderVideoBlob != nil, record.state != .rendering,
                  record.renderFailure == nil, record.renderRuleEpoch != current,
                  // A9x — and the photographer has not already declined THIS rule's catch-up on this
                  // clip. Sixth clause in the SAME guard on purpose: the already-owed idempotence below
                  // depends on the single-guard shape, and `test_reconcile_isIdempotent` pins it.
                  record.ruleEpochWaived != current else { continue }
            guard let timeline = record.videoTracks else {
                result.unevaluable.append(record.id)
                continue
            }
            let clearance = timeline.clearanceStats()
            if clearance.floorDemotedObservations > 0 || clearance.bridgeHeldObservations > 0 {
                // Owed. The epoch stamp is deliberately NOT advanced here — `setVideoRender` stamps it when the
                // re-render actually lands, so a kill between this journal write and that render leaves the clip
                // still stale and still owed rather than falsely marked current.
                result.enqueued.append(record.id)
                // AN ALREADY-OWED CLIP IS NOT REWRITTEN. This runs on every Light Table open, not only at
                // launch, and an owed clip stays stale-stamped until its re-render lands — so without this the
                // same records would be re-upserted on every single open until they rendered.
                guard record.reRenderOwed != true else { continue }
                record.reRenderOwed = true
            } else {
                record.renderRuleEpoch = current
                result.confirmedUnchanged.append(record.id)
            }
            try journal.upsert(record)
        }
        return result
    }

    /// A89 — the verdict-rule epoch a render is recorded as consistent with (`PocketRecord.renderRuleEpoch`).
    /// O(1) sidecar read. Nil means a render sealed before the stamp existed.
    func renderRuleEpoch(for id: UUID) throws -> String? {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        return record.renderRuleEpoch
    }

    /// A89 TEST SEAM — force a record's rule-epoch stamp, to stand up the one state the tests cannot otherwise
    /// reach: a render sealed under an EARLIER rule. Nothing in the app calls this. It exists because every
    /// real write path stamps the CURRENT epoch by construction, which is the property under test and so
    /// cannot also be the way the fixture is built.
    func forceRuleEpochForTesting(id: UUID, epoch: String?) throws {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        record.renderRuleEpoch = epoch
        try journal.upsert(record)
    }

    /// A69/A13 — forget a recorded render failure. Called when a render SUCCEEDS, so a clip that failed once and
    /// then worked is not carrying a history that would make its next unrelated failure look terminal.
    ///
    /// Silent on an unknown id, unlike its siblings: this runs on the success path beside `setVideoRender`, and
    /// throwing here would fail a render that has already produced its movie.
    /// A9x — the photographer declined THIS rule's catch-up on this clip ("Keep this version" on a failed
    /// re-development). Puts the notice down AND settles the ask, so the reconciler stops re-offering it on
    /// every open. A later rule mints a different epoch and the offer is made again.
    ///
    /// Without this, dismissing cleared the failure — the ONLY clause making the reconciler skip the clip —
    /// while leaving the rule stamp stale. The next open re-marked the clip owed and the next launch re-ran
    /// the very develop the photographer had just declined, forever, at a Pass-2 re-encode each time.
    func waiveRuleEpoch(id: UUID) {
        // Precondition kept deliberately: `dismissReRenderFailure` guards only on `isVideo && !isRendering`,
        // so without this a stray call would write a durable waiver where today it writes nothing.
        guard var record = try? journal.loadOne(id), record.renderFailure != nil else { return }
        record.renderFailure = nil
        record.renderFailureSignature = nil
        record.renderFailureRepeats = nil
        // Only a RULE obligation can be waived. `dismissReRenderFailure` is reachable for all four
        // re-development shapes (rule catch-up, manual Render again, correction, resume); without this guard,
        // declining a CORRECTION re-render would silently waive a rule obligation never shown to anyone.
        if record.renderRuleEpoch != VideoVerdictRuleEpoch.current {
            record.ruleEpochWaived = VideoVerdictRuleEpoch.current
        }
        record.reRenderOwed = nil
        try? journal.upsert(record)
    }

    func clearRenderFailure(id: UUID) {
        guard var record = try? journal.loadOne(id), record.renderFailure != nil else { return }
        record.renderFailure = nil
        record.renderFailureSignature = nil
        record.renderFailureRepeats = nil
        try? journal.upsert(record)
    }

    /// The render-owed capture geometry for a video item (`PocketRecord.captureGeometry`). O(1) sidecar read,
    /// mirroring `videoTracks(for:)`. Nil means the record carries no stamp at all — for a video item that is an
    /// assertion failure after the reconcile migration, and `VideoRenderWorker.renderOne` treats it as one.
    func captureGeometry(for id: UUID) throws -> CaptureGeometry? {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        return record.captureGeometry
    }

    /// Whether a pocket item is a Live Photo (#669). O(1) sidecar read.
    func isLivePhoto(_ id: UUID) throws -> Bool {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        return record.isLivePhoto == true
    }

    /// Decrypt the sealed full-res shutter still for a Live Photo when present (#669). Returns nil when
    /// the item is not Live or the shutter still was never sealed (movie-res key photo only).
    func decryptLivePhotoShutterStill(_ id: UUID) throws -> CGImage? {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard record.isLivePhoto == true else { return nil }
        guard blobs.exists(name: record.originalBlob) else { return nil }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        return try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.originalBlob), with: key))
    }

    /// Attach the produced render to a `.rendering` video item and flip it to `.undecided` (reviewable). Seals
    /// the OBSCURED render MOVIE to `<id>.rendervid.enc`, the obscured POSTER to the item's render-image blob
    /// (`<id>.render.enc`, reusing the still image-seal machinery), and regenerates the thumbnail from that
    /// poster so the strip shows the obscured render instead of the placeholder tile. Re-uses the item's existing
    /// per-item content key (the original movie stays sealed under the SAME key). Updates the face set and,
    /// when supplied, the Pass-1 per-track timeline (#665) so loupe corrections can target whole tracks.
    ///
    /// `styleToken` is the obscure-style vocabulary token the render was actually developed in (UI2S-3). It is
    /// the video twin of the still path's `putUndecided(styleToken:)`: the render worker resolves the style once
    /// and passes its `.token` here, so the provenance stamp reads the real look (not the legacy Gaussian) and a
    /// later re-obscure uses the render-time style rather than the current dial. `nil` leaves the recorded style
    /// unchanged (e.g. a re-render after a loupe correction that keeps the original style), matching the
    /// nil-means-unchanged contract of `update(_:render:faces:styleToken:)`.
    func setVideoRender(id: UUID, renderMovie: Data, posterRender: CGImage, faces: [FaceRecord],
                        videoTracks: VideoTrackTimeline? = nil, styleToken: String? = nil) throws {
        guard var record = try journal.loadOne(id) else {     // O(1) — rewrite ONE sidecar
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let renderVideoName = "\(id).rendervid.enc"
        try blobs.write(try BlobCrypto.seal(renderMovie, with: key), name: renderVideoName)
        // Obscured poster -> the render IMAGE blob (same seal path stills use), then a fresh thumbnail from it.
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(posterRender), with: key), name: record.renderBlob)
        let thumbName = record.thumbnailBlob ?? "\(id).thumb.enc"
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(Self.thumbnail(of: posterRender)), with: key),
                        name: thumbName)
        record.thumbnailBlob = thumbName
        record.renderVideoBlob = renderVideoName
        record.faces = faces
        if let videoTracks { record.videoTracks = videoTracks }
        if let styleToken { record.styleToken = styleToken }  // nil = leave the recorded style unchanged
        record.state = .undecided                             // render produced -> now reviewable
        // A91 — this render answers any journaled re-development ask, so the ask is no longer owed. Cleared in
        // the SAME upsert as the render it answers: the two facts cannot tear across a crash.
        record.reRenderOwed = nil
        // A89 — stamp the verdict rule these pixels were decided by, in that same upsert and for the same
        // reason. A render whose stamp could tear away from it is a render the reconciler would either re-run
        // for nothing or, worse, leave stale believing it current.
        record.renderRuleEpoch = VideoVerdictRuleEpoch.current
        // A9x — and it spends any waiver with it. These pixels ARE made under the current rule now, so the
        // record of a declined offer has nothing left to suppress.
        record.ruleEpochWaived = nil
        try journal.upsert(record)
    }

    /// Decrypt a video item's UNOBSCURED ORIGINAL MOVIE on demand (for re-review). Mirrors `decryptOriginal`;
    /// returns opaque movie bytes (the store never transcodes). Throws loud if the item is not a video (no
    /// `originalVideoBlob`), the blob is missing, or the key is gone. NEVER routed to Apple Photos — this is the
    /// unobscured original, held in memory only for the duration of the caller's use.
    func decryptOriginalVideo(_ id: UUID) throws -> Data {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard let name = record.originalVideoBlob else { throw StoreError.blobMissing("\(id).origvid.enc") }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        return try BlobCrypto.open(try blobs.read(name: name), with: key)
    }

    /// Does this item still hold its SEALED ORIGINAL movie — the blob a re-render renders from? True only
    /// when the record exists, names an original-movie blob, and that blob is actually on disk (never
    /// decrypted here — presence is the question, not content).
    ///
    /// The Light Table's "Render again" action (A-T91) asks this before offering itself. For every
    /// pre-publish video item the answer is yes by construction: `isIntact` requires the original at
    /// reconcile, `saveOneToPhotos` leaves the item (original included) on the table, and the only deletion
    /// path is `shred`, which removes the whole item. So a false here means the item is gone or the pocket
    /// is torn — and the action must NOT appear, rather than surface later as a decrypt failure blaming the
    /// clip. Fail-closed on a read error for the same reason: an unreadable sidecar is not a sealed original.
    func hasSealedOriginalVideo(_ id: UUID) -> Bool {
        guard let record = try? journal.loadOne(id), let name = record.originalVideoBlob else { return false }
        return blobs.exists(name: name)
    }

    /// Does this item already hold a PRODUCED obscured render movie — journal-record truth, O(1), no decrypt.
    ///
    /// The render pump's re-render detection (`VideoRenderWorker.pass1Override`): a yes means this clip's
    /// verdicts are SEALED facts and any Pass-1 skip decision is about a record that must not be re-derived.
    /// The RECORD is the answer, deliberately not the blob: a re-render's source is always the sealed
    /// ORIGINAL, so a render blob that has gone missing changes nothing about what the record promised — the
    /// re-render simply writes a fresh one. THROWS on a torn journal rather than answering; a swallowed read
    /// error here is exactly the silent downgrade-to-re-analysis the caller exists to refuse.
    func hasProducedVideoRender(_ id: UUID) throws -> Bool {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        return record.renderVideoBlob != nil
    }

    /// Decrypt a video item's OBSCURED RENDER MOVIE on demand (hydration / develop). Mirrors `decryptRender`;
    /// returns opaque movie bytes. Throws loud if the render is not yet produced (`.rendering`), the blob is
    /// missing, or the key is gone.
    func decryptRenderVideo(_ id: UUID) throws -> Data {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard let name = record.renderVideoBlob else { throw StoreError.blobMissing("\(id).rendervid.enc") }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        return try BlobCrypto.open(try blobs.read(name: name), with: key)
    }

    /// The owned filename prefix for the DEVELOP temps (`developRenderVideo` / `developLivePhoto`): decrypted
    /// OBSCURED derivatives staged in `temporaryDirectory` just long enough for the Photos save to copy them.
    /// Deliberately distinctive, exactly like `LightTablePlaybackTemp.filenamePrefix`: the directory is shared
    /// with system machinery, and the launch sweep (`LightTablePlaybackTemp.sweptPrefixes`, where this prefix is
    /// registered) matches on it — a develop interrupted by a crash / force-quit still gets its temps reaped
    /// next launch. The in-function `defer` deletes stay the primary mechanism.
    static let developTempFilenamePrefix = "myclick-pocket-develop-"

    /// Develop a video item's OBSCURED render movie to Apple Photos: decrypt it to a temp `.mov` (owned prefix,
    /// complete file protection + backup exclusion, reaper-covered — see `developTempFilenamePrefix`), hand the
    /// URL to the `VideoSaving` conformer, and delete the temp. NEVER the original movie (privacy invariant). The
    /// identity-free provenance stamp (ADR-0014) is assembled here — the SAME token the stills carry, RECOMPUTED
    /// from the final face set plus the accountable `photographerEmail` — and the saver bakes it into the movie's
    /// QuickTime `mdta` + XMP metadata before Apple Photos sees it.
    private func developRenderVideo(_ record: PocketRecord, using videoSaver: VideoSaving?,
                                    photographerEmail: String?) async throws {
        guard let name = record.renderVideoBlob else { throw StoreError.blobMissing("\(record.id).rendervid.enc") }
        guard let videoSaver else { throw StoreError.videoSaverUnavailable(record.id) }   // fail loud, no fallback
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let movie = try BlobCrypto.open(try blobs.read(name: name), with: key)
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Self.developTempFilenamePrefix)\(record.id).mov")
        // `writeProtected` = atomic write + `NSFileProtectionComplete` + backup exclusion, fail-loud (#449) —
        // the same at-rest posture every other decrypted temp carries. The saver's awaited `performChanges`
        // copies the file before returning, so the eager `defer` delete below stays safe.
        try FileProtection.writeProtected(movie, to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
        let stamp = ProvenanceStamp.from(record: record, appVersion: appVersion,
                                         photographerEmail: photographerEmail)
        try await videoSaver.save(videoAt: tmp, stamp: stamp)
    }

    /// Develop a Live Photo (#669 / PROTOCOL §8.18): re-pair the OBSCURED key still + OBSCURED render movie
    /// with a shared content identifier, then write both via `LivePhotoSaving`. NEVER the sealed original
    /// movie or unobscured shutter still. Crypto-shred of the pocket original happens in `commit` after this.
    ///
    /// Key-photo resolution (ADR-0034 §2.9 / D12):
    /// - Default (`keyPhotoTimeSeconds == nil`): full-res obscured shutter still from `renderBlob`
    ///   (the render worker wrote the obscured shutter there when sealed; else movie-res poster).
    /// - Loupe scrub pick: movie-res frame extracted from the OBSCURED render movie at that time.
    ///   The full-res `renderBlob` is preserved so restoring the shutter default does not need a re-render.
    private func developLivePhoto(_ record: PocketRecord, using liveSaver: LivePhotoSaving?,
                                  photographerEmail: String?) async throws {
        guard record.isLivePhoto == true else { throw StoreError.itemNotFound(record.id) }
        guard let renderVideoName = record.renderVideoBlob else {
            throw StoreError.blobMissing("\(record.id).rendervid.enc")
        }
        guard let liveSaver else { throw StoreError.livePhotoSaverUnavailable(record.id) }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let contentId = record.livePhotoContentIdentifier ?? UUID().uuidString

        let movieData = try BlobCrypto.open(try blobs.read(name: renderVideoName), with: key)

        // All three temps are decrypted OBSCURED derivatives: owned prefix so the launch reaper
        // (`LightTablePlaybackTemp.sweptPrefixes`) is their crash backstop; the `defer` deletes stay primary.
        // The raw movie lands via `writeProtected` (atomic + complete protection + backup exclusion, #449);
        // the two paired outputs are created by AVFoundation/ImageIO writers, so their posture is retrofitted
        // with `protectExisting` after pairing, below.
        let tmpDir = FileManager.default.temporaryDirectory
        let rawMovie = tmpDir.appendingPathComponent("\(Self.developTempFilenamePrefix)\(record.id)-raw.mov")
        let pairedStill = tmpDir.appendingPathComponent("\(Self.developTempFilenamePrefix)\(record.id)-live.heic")
        let pairedMovie = tmpDir.appendingPathComponent("\(Self.developTempFilenamePrefix)\(record.id)-live.mov")
        try FileProtection.writeProtected(movieData, to: rawMovie)
        defer {
            try? FileManager.default.removeItem(at: rawMovie)
            try? FileManager.default.removeItem(at: pairedStill)
            try? FileManager.default.removeItem(at: pairedMovie)
        }

        let keyTime: CMTime
        let stillImage: CGImage
        if let seconds = record.keyPhotoTimeSeconds {
            // Movie-res scrub pick — extract from the OBSCURED render movie (never the sealed original).
            keyTime = CMTime(seconds: seconds, preferredTimescale: 600)
            stillImage = try Self.extractStill(fromMovieAt: rawMovie, at: keyTime)
        } else {
            // Full-res shutter / default poster preserved in renderBlob.
            keyTime = .zero
            stillImage = try ImageCodec.decode(
                try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
        }

        // Provenance (ADR-0014): assemble the stamp ONCE — the SAME identity-free token the stills and plain
        // videos carry (counts recomputed from the final face set) plus the accountable `photographerEmail` —
        // and stamp BOTH halves during pairing, in the same single AVFoundation pass that writes the pairing
        // metadata, so the developed Live Photo carries provenance on the still (EXIF+XMP) AND the movie
        // (QuickTime mdta + XMP). Fail loud: the stamp build throws rather than develop an unstamped Live Photo.
        let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
        let stamp = ProvenanceStamp.from(record: record, appVersion: appVersion,
                                         photographerEmail: photographerEmail)
        let movieStampItems = try ProvenanceVideoWriter.metadataItems(for: stamp)

        try LivePhotoPairing.writePairedStill(stillImage, contentIdentifier: contentId,
                                              provenance: stamp, to: pairedStill)
        try LivePhotoPairing.writePairedMovie(from: rawMovie, contentIdentifier: contentId,
                                              keyPhotoTime: keyTime, to: pairedMovie,
                                              extraMetadata: movieStampItems)
        // Retrofit the at-rest posture the pairing writers cannot set at write time. Fail-loud: a temp we
        // cannot harden aborts the develop (everything stays sealed in the pocket, the `defer` clears the
        // temps, and the user can retry) rather than silently degrading the posture.
        try FileProtection.protectExisting(pairedStill)
        try FileProtection.protectExisting(pairedMovie)
        try await liveSaver.saveLivePhoto(stillAt: pairedStill, pairedVideoAt: pairedMovie, stamp: stamp)
    }

    /// Extract an upright still from an OBSCURED movie at `time` (Live Photo key-photo scrub / develop).
    private static func extractStill(fromMovieAt url: URL, at time: CMTime) throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<CGImage, Error>!
        generator.generateCGImageAsynchronously(for: time) { image, _, error in
            if let image { outcome = .success(image) }
            else { outcome = .failure(error ?? StoreError.codec) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }

    /// Switch off the Light Table: write each stamped item's render to Photos and crypto-shred its original;
    /// leave undecided items in place. Enumerates all sidecars (`journal.load`), then journals per item — the
    /// per-item saved-to-Photos flag is persisted to that item's OWN sidecar (`upsert`) BEFORE the shred, so an
    /// interrupted commit re-running on the next launch neither saves a photo twice nor loses one (ADR-0008
    /// §Atomicity — the same per-item journaling, now one file each instead of a shared journal).
    /// A `.rendering` video item is never `.stamped`, so the `where record.state == .stamped` filter skips it —
    /// it is not developable until its render exists. A stamped LIVE PHOTO develops via `livePhotoSaver`
    /// (obscured still + paired movie); a stamped plain VIDEO develops via `videoSaver`; a still via `saver`.
    /// Missing savers fail loud — never a silent skip.
    /// `photographerEmail` is the signed-in account's email, resolved by the develop caller (a `@MainActor`
    /// leak-boundary site) and threaded down onto the stamp as the accountability field (ADR-0025). `nil` when
    /// it could not be resolved — the photo still develops (the stamp is a marker, not court-proof). The store
    /// never reads or persists it; it only forwards it onto the stamp at assembly.
    func commit(using saver: PhotoSaving, videoSaver: VideoSaving? = nil,
                livePhotoSaver: LivePhotoSaving? = nil, photographerEmail: String? = nil) async throws {
        for record in try journal.load() where record.state == .stamped {
            if !record.savedToPhotos {
                if record.isLivePhoto == true {
                    try await developLivePhoto(record, using: livePhotoSaver,
                                               photographerEmail: photographerEmail)
                } else if record.renderVideoBlob != nil {
                    // VIDEO: develop the obscured render movie (never the sealed original movie).
                    try await developRenderVideo(record, using: videoSaver,
                                                 photographerEmail: photographerEmail)
                } else {
                    let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
                    let render = try ImageCodec.decode(
                        try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
                    // Build the identity-free provenance stamp from the FULL record (mode + Click ids persisted by
                    // the seal caller; kept/obscured RECOMPUTED here from the final face set — nothing extra stored).
                    let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
                    let stamp = ProvenanceStamp.from(record: record, appVersion: appVersion,
                                                     photographerEmail: photographerEmail)
                    try await saver.save(render, stamp: stamp)
                }
                var updated = record
                updated.savedToPhotos = true
                try journal.upsert(updated)     // persist "saved" to this item's sidecar BEFORE shredding
            }
            try shred(record.id)                // shred destroys ALL blobs, incl. both movie blobs
        }
    }

    /// Save ONE item's obscured render to Apple Photos — the §13 My Photos band of the Publish gesture (the
    /// rename of the old "Develop"-to-Photos action; there is no "develop" verb any more). This is the LEAK
    /// BOUNDARY: writing to Apple Photos can reach iCloud and cannot be taken back, so the caller (the band
    /// rack) inherits the table's irreversible-write discipline. Unlike `commit`, this saves a SINGLE item and
    /// does NOT crypto-shred it — the photo stays on the Light Table (you may also Publish it into a Click).
    /// The identity-free provenance stamp is built from the full record exactly as `commit` does (ADR-0014).
    /// Idempotent: an already-saved item is a no-op (its sidecar's `savedToPhotos` is set). Fail-loud (throws).
    func saveOneToPhotos(_ id: UUID, using saver: PhotoSaving, videoSaver: VideoSaving? = nil,
                         livePhotoSaver: LivePhotoSaving? = nil, photographerEmail: String? = nil) async throws {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard !record.savedToPhotos else { return }
        // A9x — THE LEAK BOUNDARY. A clip owing a rule catch-up still has its OLD render on disk; that
        // is the picture the tightening exists to correct, and out is a one-way door. Keyed on
        // `reRenderOwed`, NEVER on the epoch stamp: a legacy clip with no sealed timeline is never
        // stamped at all, so an epoch-keyed gate would lock every legacy clip out forever.
        guard record.reRenderOwed != true else { throw StoreError.renderCatchUpInFlight(id) }
        if record.isLivePhoto == true {
            try await developLivePhoto(record, using: livePhotoSaver,
                                       photographerEmail: photographerEmail)
        } else if record.renderVideoBlob != nil {
            // VIDEO: develop the obscured render MOVIE (never the sealed original) via the video saver.
            try await developRenderVideo(record, using: videoSaver,
                                         photographerEmail: photographerEmail)
        } else {
            let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
            let render = try ImageCodec.decode(
                try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
            let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
            let stamp = ProvenanceStamp.from(record: record, appVersion: appVersion,
                                             photographerEmail: photographerEmail)
            try await saver.save(render, stamp: stamp)
        }
        var updated = record
        updated.savedToPhotos = true
        try journal.upsert(updated)     // persist "saved" so a re-flick into My Photos is idempotent
    }

    /// Verify the pocket on launch (ADR-0008 §Reconcile): enumerate the SIDECARS, drop any whose blobs vanished
    /// (a torn write), and delete orphan blob files with no sidecar. The pocket persists — it is not emptied.
    /// Sidecar-driven instead of journal-driven, but the same reconcile: torn writes and orphans heal
    /// per item, no global lock.
    ///
    /// It also carries the one-time CAPTURE-GEOMETRY migration for video records (see the loop below). That rides
    /// here rather than in its own pass because this loop already decrypts and re-writes sidecars, so the
    /// migration costs no additional I/O — and because this is the one sweep guaranteed to see every record.
    /// Note this is NOT launch-only: `ViewfinderModel` and the streaming rig call it too, so nothing added here
    /// may log per record or do work that is not already idempotent and cheap on the second run.
    func reconcile() throws {
        // Migration is idempotent and crash-safe; re-running it here too means a launch that calls reconcile
        // without re-init (or after a torn init) still retires any legacy journal (ADR-0008 §Migration).
        try journal.migrateLegacyJournalIfPresent()

        let records = try journal.load()
        var kept: [PocketRecord] = []
        for record in records {
            // The load-bearing blobs are what a record cannot be re-reviewed / developed without. For a STILL
            // they are the original + render images. For a VIDEO the unobscured source is the MOVIE, so a
            // `.rendering` item (render not yet produced) is kept as long as its original movie is on disk, and a
            // rendered video is kept while its original + render movies + render poster are present. A record
            // missing its load-bearing blobs is a torn write and is dropped — its blobs AND sidecar deleted
            // (ADR-0008). The thumbnail blob is NOT load-bearing (re-derived from the render on load).
            if Self.isIntact(record, blobs: blobs) {
                // ONE-TIME CAPTURE-GEOMETRY MIGRATION. Every video sealed before the render took over the upright
                // + crop + scale has those operations ALREADY in its pixels, and says so with an explicit
                // `.legacyPreBaked` stamp. Stamping it is what lets `VideoRenderWorker.renderOne` treat a MISSING
                // geometry as the assertion it is — after this pass, an unstamped video record is a record written
                // wrong, not an old one, and the refusal there becomes unreachable in normal operation.
                //
                // IT KEYS OFF `originalVideoBlob`, NEVER OFF THE RECORD'S AGE. Age would stamp a meaningless
                // geometry onto every still in the pocket and rewrite every sidecar to do it; the movie blob is
                // the exact and only question being asked.
                //
                // IT RIDES THE LOOP THAT WAS ALREADY LOADING AND RE-WRITING SIDECARS, so it adds no I/O pass — and
                // it runs on the KEPT branch only, because `reconcile` is also what DROPS torn records and an
                // upsert on the other branch would resurrect one. `reconcile` is called on every camera open, not
                // only at launch, so there is deliberately no per-record log here: the write happens once per
                // record and every later run finds the stamp already present and does nothing.
                if record.originalVideoBlob != nil, record.captureGeometry == nil {
                    var migrated = record
                    migrated.captureGeometry = .legacyPreBaked
                    try journal.upsert(migrated)
                    kept.append(migrated)
                } else {
                    kept.append(record)
                }
            } else {
                for name in Self.blobNames(of: record) { try blobs.delete(name: name) }
                try journal.remove(record.id)     // drop the dangling sidecar
            }
        }

        // Orphan blobs: any `*.enc` that is NOT a metadata sidecar (`*.meta.enc`) and is referenced by no kept
        // record — a torn write that wrote blobs but never its commit-marker sidecar (ADR-0008 §Atomicity). The
        // depth and video blobs MUST be in the referenced set or the sweep would delete a kept item's sealed
        // capture depth or movies.
        let referenced = Set(kept.flatMap { Self.blobNames(of: $0) })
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

/// A pocket item as the UI consumes it: the decrypted SMALL THUMBNAIL for display (wave-lazy-render — never the
/// full render, which is hydrated on demand via `decryptRender`), plus the metadata needed to re-review. The
/// original AND the full render are decrypted on demand, never eagerly. `displayOrder` is the resolved
/// strip-order key (issue #153 item 2) — the persisted value or the legacy `createdAt` fallback — so the session
/// sorts and splices without re-reading the journal.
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
    /// Whether this item is a VIDEO (its unobscured source is a sealed movie, not a still) — surfaced from the
    /// sidecar's `originalVideoBlob` presence. The Light Table uses it to offer in-loupe playback of the obscured
    /// render movie and to show the `.rendering` placeholder tile while its render is in flight (video/Live-Photo
    /// spine). `false` for every still and legacy item.
    var isVideo: Bool = false
    /// Pass-1 per-track decision map for a video item (#665). Nil for stills, pre-#665 video, and `.rendering`
    /// items that have not yet finished Pass 1. Surfaced so loupe corrections / attention badge can target tracks.
    var videoTracks: VideoTrackTimeline? = nil
    /// Whether this video item is a Live Photo (#669) — develop re-pairs still + movie; loupe shows key-photo.
    var isLivePhoto: Bool = false
    /// Loupe key-photo time on the obscured render movie (nil = default full-res shutter / t=0).
    var keyPhotoTimeSeconds: Double? = nil
    /// Whether the current key photo is the full-res shutter still (vs a movie-res scrub pick).
    var keyPhotoIsFullResShutter: Bool = true
    /// A69/A13 — the render failure this clip last ended on, surfaced from the sidecar so the Light Table can
    /// seed its failure state across a relaunch instead of forgetting and re-running the same doomed render.
    /// Nil = never failed, or a later attempt succeeded.
    var renderFailure: String? = nil
    /// How many times in a row this clip failed with THAT reason. Two or more is terminal. Zero when it has
    /// never failed.
    var renderFailureRepeats: Int = 0
    /// A91 — whether a RE-development of this developed video item is still owed (`PocketRecord.reRenderOwed`),
    /// surfaced so the Light Table can re-seed the ask — chrome and launch drain both — across a relaunch.
    var reRenderOwed: Bool = false
}
