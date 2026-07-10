import Foundation
import CryptoKit
import CoreGraphics
import CoreMedia
import AVFoundation
import os
import RecognitionKit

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
                      rosterVersionStamp: String? = nil) throws -> UUID {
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
        let now = Date()
        // The capture timestamp IS the append order — O(1), no scan of existing records (ADR-0008).
        let order = now.timeIntervalSince1970
        // #668: a freshly rendered still needs tap→read→OK before develop.
        let record = PocketRecord(
            id: id, state: .undecided, createdAt: now, decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: try BlobCrypto.wrap(contentKey, under: storeKey),
            originalBlob: originalName, renderBlob: renderName, thumbnailBlob: thumbName,
            faces: faces, displayOrder: order, mode: mode, clickRefs: clickRefs,
            styleToken: styleToken,
            rosterVersionStamp: rosterVersionStamp,
            attentionReasons: [.awaitingReview],
            attentionAcknowledgedAt: nil)
        try journal.upsert(record)     // commit marker, written LAST
        return id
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
                                  styleToken: record.styleToken,
                                  isVideo: record.originalVideoBlob != nil,
                                  videoTracks: record.videoTracks,
                                  rosterVersionStamp: record.rosterVersionStamp,
                                  attentionReasons: record.attentionReasons,
                                  attentionAcknowledgedAt: record.attentionAcknowledgedAt,
                                  isLivePhoto: record.isLivePhoto == true,
                                  keyPhotoTimeSeconds: record.keyPhotoTimeSeconds,
                                  keyPhotoIsFullResShutter: record.keyPhotoIsFullResShutter ?? true)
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
        try blobs.delete(name: record.originalBlob)
        try blobs.delete(name: record.renderBlob)
        if let thumbBlob = record.thumbnailBlob { try blobs.delete(name: thumbBlob) }
        // Video blobs (video/Live-Photo spine): crypto-shred must destroy ALL of an item's blobs, including both
        // movie blobs, or an unobscured original movie could survive the shred. delete is a no-op if absent.
        if let originalVideoBlob = record.originalVideoBlob { try blobs.delete(name: originalVideoBlob) }
        if let renderVideoBlob = record.renderVideoBlob { try blobs.delete(name: renderVideoBlob) }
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
    func update(_ id: UUID, render: CGImage, faces: [FaceRecord], styleToken: String? = nil) throws {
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
        try journal.upsert(record)
    }

    /// The reviewed, obscured rendition selected for a Stream publish. A video deliberately carries the
    /// rendered movie rather than its poster: the poster is display metadata only and substituting it here
    /// silently turns a video publish into a still-image publish.
    enum SealableReviewedCopy {
        case image(jpeg: Data, faces: [FaceRecord])
        case video(movie: Data, faces: [FaceRecord], timeline: VideoTrackTimeline)
    }

    /// Decrypt a reviewed item into its OBSCURED rendition + face set, for STREAMING publish — WITHOUT saving
    /// to Photos and WITHOUT shredding. Still items yield their JPEG render; rendered video items yield their
    /// render MOVIE (never its poster). Throws loud for a still-missing render, a video that has not finished
    /// rendering, or a legacy video without its track timeline — never silently degrade a video to a poster.
    ///
    /// It does NOT mutate the pocket: no state change, no shred, no Photos write. Develop (the leak boundary)
    /// stays a separate, explicitly-gated act — this is the opposite, an on-device read that produces bytes to
    /// hand to the E2EE streaming pipeline, never to Apple Photos.
    func sealableReviewedCopy(for id: UUID) throws -> SealableReviewedCopy {
        guard let record = try journal.loadOne(id) else {     // O(1) — one sidecar
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        if let videoBlob = record.renderVideoBlob {
            guard let timeline = record.videoTracks else {
                throw StoreError.blobMissing("\(id).video-timeline")
            }
            let movie = try BlobCrypto.open(try blobs.read(name: videoBlob), with: key)
            return .video(movie: movie, faces: record.faces, timeline: timeline)
        }
        let render = try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
        let jpeg = try ImageCodec.encodeJPEG(render)
        return .image(jpeg: jpeg, faces: record.faces)
    }

    /// Decrypt an item's original on demand (for re-review / manual face-fix).
    func decryptOriginal(_ id: UUID) throws -> CGImage {
        guard let record = try journal.loadOne(id) else {     // O(1) — one sidecar
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        return try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.originalBlob), with: key))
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
    func putRenderingVideo(originalMovie: Data, placeholderThumbnail: CGImage,
                           mode: String? = nil, clickRefs: [UUID]? = nil,
                           isLivePhoto: Bool = false) throws -> UUID {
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
            keyPhotoIsFullResShutter: isLivePhoto ? true : nil)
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
    func setVideoRender(id: UUID, renderMovie: Data, posterRender: CGImage, faces: [FaceRecord],
                        videoTracks: VideoTrackTimeline? = nil,
                        rosterVersionStamp: String? = nil) throws {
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
        // Prefer an explicit stamp; fall back to the timeline's stamp when the worker embeds it there.
        let stamp = rosterVersionStamp ?? videoTracks?.rosterVersionStamp
        record.rosterVersionStamp = stamp
        // #668: render finished → attention badge until tap→read→OK. Unresolved tracks raise an extra reason.
        // Preserve `.consentChanged` when this finish is a roster-driven re-render (markVideoNeedsRerender
        // raised it before resetting to `.rendering`) so the OK sheet still says consent moved.
        var reasons: [AttentionReason] = [.awaitingReview]
        if record.attentionReasons?.contains(.consentChanged) == true {
            reasons.append(.consentChanged)
        }
        if let tracks = videoTracks,
           tracks.tracks.contains(where: { $0.verdict == .obscure && $0.personID == nil }) {
            reasons.append(.unresolvedTrack)
        }
        record.attentionReasons = reasons
        record.attentionAcknowledgedAt = nil
        record.state = .undecided                             // render produced -> now reviewable
        try journal.upsert(record)
    }

    /// The frozen record-time Click set for one item (PROTOCOL §8.16). O(1) sidecar read.
    func clickRefs(of id: UUID) throws -> [UUID]? {
        try journal.loadOne(id)?.clickRefs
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

    /// Decrypt a video item's OBSCURED RENDER MOVIE on demand (hydration / develop). Mirrors `decryptRender`;
    /// returns opaque movie bytes. Throws loud if the render is not yet produced (`.rendering`), the blob is
    /// missing, or the key is gone.
    func decryptRenderVideo(_ id: UUID) throws -> Data {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard let name = record.renderVideoBlob else { throw StoreError.blobMissing("\(id).rendervid.enc") }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        return try BlobCrypto.open(try blobs.read(name: name), with: key)
    }

    /// Develop a video item's OBSCURED render movie to Apple Photos: decrypt it to a temp `.mov`, hand the URL
    /// (plus the identity-free provenance stamp assembled from the sealed record — ADR-0014) to the
    /// `VideoSaving` conformer, and delete the temp. NEVER the original movie (privacy invariant).
    private func developRenderVideo(_ record: PocketRecord, using videoSaver: VideoSaving?) async throws {
        guard let name = record.renderVideoBlob else { throw StoreError.blobMissing("\(record.id).rendervid.enc") }
        guard let videoSaver else { throw StoreError.videoSaverUnavailable(record.id) }   // fail loud, no fallback
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let movie = try BlobCrypto.open(try blobs.read(name: name), with: key)
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(record.id).mov")
        try movie.write(to: tmp, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tmp) }
        // Same stamp assembly as stills: mode + Click ids from the sidecar; kept/obscured recomputed from
        // the final face set (poster / track-derived faces sealed with the render).
        let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
        let stamp = ProvenanceStamp.from(record: record, appVersion: appVersion)
        try await videoSaver.save(videoAt: tmp, stamp: stamp)
    }

    // MARK: - Attention badge + develop gate (#668)

    /// How many pocket items currently need the photographer's eye — the Light Table rollup and the
    /// app-icon badge's Light Table half (issue #668). Excludes `.rendering` (not yet reviewable).
    func attentionCount() throws -> Int {
        try journal.load().filter(\.needsAttention).count
    }

    /// Tap→read→OK: clear the attention badge for one item so develop may proceed (D11). Does NOT
    /// develop — acknowledgement only. Fail-loud if the item is missing.
    func acknowledgeAttention(_ id: UUID, at date: Date = Date()) throws {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        record.attentionAcknowledgedAt = date
        // Keep reasons for history in the sheet copy, but acknowledgement is what clears the badge.
        // If reasons were nil (legacy), seed awaitingReview so the record is explicit.
        if record.attentionReasons == nil || record.attentionReasons?.isEmpty == true {
            record.attentionReasons = [.awaitingReview]
        }
        try journal.upsert(record)
    }

    /// Consent-change evaluation BEFORE the OK gate (PROTOCOL §8.16 / design note §5): compare the
    /// cached roster stamp to the live roster. Raises `.consentChanged` and clears acknowledgement
    /// when the roster moved, so the photographer reviews the re-consented render. Returns the
    /// updated reasons. `rosterKnown == false` fail-closes (raises consentChanged).
    @discardableResult
    func evaluateConsent(
        _ id: UUID,
        liveRosterStamp: String?,
        rosterKnown: Bool
    ) throws -> [AttentionReason] {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        let hasUnresolved = record.videoTracks?.tracks.contains {
            $0.verdict == .obscure && $0.personID == nil
        } ?? false
        let result = AttentionGate.reasonsAfterConsentEvaluation(
            previous: record.attentionReasons,
            cachedRosterStamp: record.rosterVersionStamp,
            liveRosterStamp: liveRosterStamp,
            rosterKnown: rosterKnown,
            hasUnresolvedTracks: hasUnresolved,
            wasAcknowledged: record.attentionAcknowledgedAt != nil)
        record.attentionReasons = result.reasons
        if result.clearAcknowledgement {
            record.attentionAcknowledgedAt = nil
        }
        try journal.upsert(record)
        return result.reasons
    }

    /// Persist a new roster stamp after a re-render forced by consent change (still or video).
    /// Does not clear attention — the caller re-evaluates / requires a fresh OK.
    func setRosterVersionStamp(_ id: UUID, _ stamp: String) throws {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        record.rosterVersionStamp = stamp
        try journal.upsert(record)
    }

    /// After a still's pixels were re-rendered against the live roster (PROTOCOL §8.16): stamp the
    /// new render, clear acknowledgement, and raise `.consentChanged` + `.awaitingReview` so the
    /// photographer must tap→read→OK before develop — even though the stamp now matches.
    func markRerenderedForConsentChange(_ id: UUID, stamp: String) throws {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        record.rosterVersionStamp = stamp
        record.attentionAcknowledgedAt = nil
        var reasons = record.attentionReasons ?? []
        if !reasons.contains(.consentChanged) { reasons.append(.consentChanged) }
        if !reasons.contains(.awaitingReview) { reasons.insert(.awaitingReview, at: 0) }
        var seen = Set<AttentionReason>()
        record.attentionReasons = reasons.filter { seen.insert($0).inserted }
        try journal.upsert(record)
    }

    /// Reset a rendered VIDEO item back to `.rendering` so the background worker re-runs Pass 1+2
    /// against the live roster (PROTOCOL §8.16).
    ///
    /// The prior obscured render movie is **kept on disk** until the new seal lands (`setVideoRender`
    /// overwrites the same blob name). Deleting it up-front raced with an in-flight show-anyway /
    /// Pass-2 re-render (torn ciphertext → `StoreError.crypto`) and left nothing to restore when the
    /// roster re-render failed — the failure path then crypto-shredded the sealed original. Clearing
    /// `videoTracks` forces Pass 1 (never reuse a stale editorial timeline against a new roster).
    /// The sealed original movie is untouched. Raises `.consentChanged` and clears acknowledgement.
    /// Fail-loud if the item is missing or is not a video.
    func markVideoNeedsRerender(_ id: UUID) throws {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard record.originalVideoBlob != nil else {
            throw StoreError.notAVideo(id)
        }
        // Keep `renderVideoBlob` name + bytes as a recoverable fallback. Worker kick must NOT treat
        // "render present + tracks present" as a show-anyway Pass-2 override — tracks are cleared below.
        record.state = .rendering
        record.faces = []
        record.videoTracks = nil
        record.rosterVersionStamp = nil
        record.attentionAcknowledgedAt = nil
        record.attentionReasons = [.awaitingReview, .consentChanged]
        try journal.upsert(record)
    }

    /// After a roster-driven video re-render fails: if a prior obscured render is still sealed, flip
    /// back to `.undecided` so the Light Table keeps a reviewable (stale-consent) movie instead of
    /// shredding the original. Returns true when restored. Fail-loud only on missing item.
    @discardableResult
    func restoreVideoAfterFailedRerender(_ id: UUID) throws -> Bool {
        guard var record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard record.originalVideoBlob != nil else { throw StoreError.notAVideo(id) }
        guard let name = record.renderVideoBlob, blobs.exists(name: name) else { return false }
        // Prior render is intact — leave it reviewable, keep consentChanged so develop stays gated.
        record.state = .undecided
        var reasons = record.attentionReasons ?? []
        if !reasons.contains(.consentChanged) { reasons.append(.consentChanged) }
        if !reasons.contains(.awaitingReview) { reasons.insert(.awaitingReview, at: 0) }
        var seen = Set<AttentionReason>()
        record.attentionReasons = reasons.filter { seen.insert($0).inserted }
        record.attentionAcknowledgedAt = nil
        // Stamp stays nil / stale so the next roster refresh retries the re-render.
        try journal.upsert(record)
        return true
    }

    /// Hard develop gate for one record (PROTOCOL §8.16). Throws `developBlocked` fail-closed.
    /// Computes the live stamp from THIS record's frozen clickRefs against the provided roster.
    private func assertDevelopAllowed(
        _ record: PocketRecord,
        liveRoster: [EnrolledPerson]?,
        rosterKnown: Bool
    ) throws {
        let liveStamp: String? = {
            guard rosterKnown, let liveRoster else { return nil }
            return RosterVersionStamp.make(roster: liveRoster, clickRefs: record.clickRefs)
        }()
        let permission = AttentionGate.canDevelop(
            state: record.state,
            reasons: record.attentionReasons,
            acknowledgedAt: record.attentionAcknowledgedAt,
            cachedRosterStamp: record.rosterVersionStamp,
            liveRosterStamp: liveStamp,
            rosterKnown: rosterKnown)
        if case .blocked(let reason) = permission {
            throw StoreError.developBlocked(record.id, reason)
        }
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
    private func developLivePhoto(_ record: PocketRecord, using liveSaver: LivePhotoSaving?) async throws {
        guard record.isLivePhoto == true else { throw StoreError.itemNotFound(record.id) }
        guard let renderVideoName = record.renderVideoBlob else {
            throw StoreError.blobMissing("\(record.id).rendervid.enc")
        }
        guard let liveSaver else { throw StoreError.livePhotoSaverUnavailable(record.id) }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        let contentId = record.livePhotoContentIdentifier ?? UUID().uuidString

        let movieData = try BlobCrypto.open(try blobs.read(name: renderVideoName), with: key)

        let tmpDir = FileManager.default.temporaryDirectory
        let rawMovie = tmpDir.appendingPathComponent("\(record.id)-raw.mov")
        let pairedStill = tmpDir.appendingPathComponent("\(record.id)-live.heic")
        let pairedMovie = tmpDir.appendingPathComponent("\(record.id)-live.mov")
        try movieData.write(to: rawMovie, options: .atomic)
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

        try LivePhotoPairing.writePairedStill(stillImage, contentIdentifier: contentId, to: pairedStill)
        try LivePhotoPairing.writePairedMovie(from: rawMovie, contentIdentifier: contentId,
                                              keyPhotoTime: keyTime, to: pairedMovie)
        try await liveSaver.saveLivePhoto(stillAt: pairedStill, pairedVideoAt: pairedMovie, stamp: nil)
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
    ///
    /// #668 develop gate: each item must be tap→read→OK'd and pass the hard roster re-check (per-item
    /// stamp from frozen clickRefs). Pass `liveRoster` / `rosterKnown` from the current roster; omit only
    /// in legacy tests that seed acknowledgement + matching stamps themselves (defaults fail-closed).
    func commit(using saver: PhotoSaving, videoSaver: VideoSaving? = nil,
                livePhotoSaver: LivePhotoSaving? = nil,
                liveRoster: [EnrolledPerson]? = nil, rosterKnown: Bool = false) async throws {
        for record in try journal.load() where record.state == .stamped {
            if !record.savedToPhotos {
                try assertDevelopAllowed(record, liveRoster: liveRoster, rosterKnown: rosterKnown)
                if record.isLivePhoto == true {
                    try await developLivePhoto(record, using: livePhotoSaver)
                } else if record.renderVideoBlob != nil {
                    // VIDEO: develop the obscured render movie (never the sealed original movie).
                    try await developRenderVideo(record, using: videoSaver)
                } else {
                    let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
                    let render = try ImageCodec.decode(
                        try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
                    // Build the identity-free provenance stamp from the FULL record (mode + Click ids persisted by
                    // the seal caller; kept/obscured RECOMPUTED here from the final face set — nothing extra stored).
                    let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
                    let stamp = ProvenanceStamp.from(record: record, appVersion: appVersion)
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
    /// #668: hard attention + roster gate before the Photos write.
    func saveOneToPhotos(_ id: UUID, using saver: PhotoSaving, videoSaver: VideoSaving? = nil,
                         livePhotoSaver: LivePhotoSaving? = nil,
                         liveRoster: [EnrolledPerson]? = nil, rosterKnown: Bool = false) async throws {
        guard let record = try journal.loadOne(id) else { throw StoreError.itemNotFound(id) }
        guard !record.savedToPhotos else { return }
        try assertDevelopAllowed(record, liveRoster: liveRoster, rosterKnown: rosterKnown)
        if record.isLivePhoto == true {
            try await developLivePhoto(record, using: livePhotoSaver)
        } else if record.renderVideoBlob != nil {
            // VIDEO: develop the obscured render MOVIE (never the sealed original) via the video saver.
            try await developRenderVideo(record, using: videoSaver)
        } else {
            let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
            let render = try ImageCodec.decode(
                try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
            let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
            let stamp = ProvenanceStamp.from(record: record, appVersion: appVersion)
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
                kept.append(record)
            } else {
                for name in Self.blobNames(of: record) { try blobs.delete(name: name) }
                try journal.remove(record.id)     // drop the dangling sidecar
            }
        }

        // Orphan blobs: any `*.enc` that is NOT a metadata sidecar (`*.meta.enc`) and is referenced by no kept
        // record — a torn write that wrote blobs but never its commit-marker sidecar (ADR-0008 §Atomicity). The
        // video blobs MUST be in the referenced set or the sweep would delete a kept item's sealed movies.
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
    /// The obscure-style token the persisted render is in (nil = pre-styles legacy), surfaced from
    /// the sidecar so the Light Table session can seed its per-photo style map across relaunches.
    var styleToken: String? = nil
    /// Whether this item is a VIDEO (its unobscured source is a sealed movie, not a still) — surfaced from the
    /// sidecar's `originalVideoBlob` presence. The Light Table uses it to offer in-loupe playback of the obscured
    /// render movie and to show the `.rendering` placeholder tile while its render is in flight (video/Live-Photo
    /// spine). `false` for every still and legacy item.
    var isVideo: Bool = false
    /// Pass-1 per-track decision map for a video item (#665). Nil for stills, pre-#665 video, and `.rendering`
    /// items that have not yet finished Pass 1. Surfaced so loupe corrections / attention badge can target tracks.
    var videoTracks: VideoTrackTimeline? = nil
    /// Roster-version stamp the current render was computed against (#668 / PROTOCOL §8.16).
    var rosterVersionStamp: String? = nil
    /// Active attention reasons for the Light Table badge (#668).
    var attentionReasons: [AttentionReason]? = nil
    /// When the photographer completed tap→read→OK (#668). Nil blocks develop.
    var attentionAcknowledgedAt: Date? = nil

    var needsAttention: Bool {
        AttentionGate.needsAttention(
            state: state,
            reasons: attentionReasons,
            acknowledgedAt: attentionAcknowledgedAt)
    }
    /// Whether this video item is a Live Photo (#669) — develop re-pairs still + movie; loupe shows key-photo.
    var isLivePhoto: Bool = false
    /// Loupe key-photo time on the obscured render movie (nil = default full-res shutter / t=0).
    var keyPhotoTimeSeconds: Double? = nil
    /// Whether the current key photo is the full-res shutter still (vs a movie-res scrub pick).
    var keyPhotoIsFullResShutter: Bool = true
}
