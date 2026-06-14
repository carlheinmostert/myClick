import Foundation
import CryptoKit
import CoreGraphics

/// The encrypted pocket — the persistent backing store for undecided Light Table
/// frames. Headless: no camera, no UI. Per ADR-0006 / PROTOCOL.md §8.8-8.9.
final class EncryptedPocketStore {
    private let blobs: EncryptedBlobStore
    private let journal: PocketJournal
    private let storeKey: SymmetricKey
    private let directory: URL

    init(directory: URL, keyProvider: StoreKeyProviding) throws {
        self.directory = directory
        self.storeKey = try keyProvider.storeKey()
        self.blobs = try EncryptedBlobStore(directory: directory)
        self.journal = PocketJournal(
            url: directory.appendingPathComponent("journal.enc"), storeKey: storeKey)
    }

    /// The thumbnail's longest-side cap in pixels (wave-lazy-render). Small enough that holding one per frame
    /// for a whole 800-photo table costs a few MB total — the strip plate never needs more than a few hundred
    /// px on screen — yet large enough that the strip plate reads crisply before the full render hydrates.
    static let thumbnailMaxDimension = 512

    /// Persist a captured frame as an undecided pocket item. Returns its id. The new capture lands at the END
    /// of the strip order (`displayOrder`, issue #153 item 2) — just past the latest item present — so a fresh
    /// shot always appends, and a reopen restores the same order the user curated.
    ///
    /// THUMBNAIL AT PERSIST TIME (wave-lazy-render): a small downscale of the obscured render is encrypted to
    /// its own blob now, so `loadAll` can bring in thumbnails ONLY (never the full 12-megapixel render for every
    /// frame — the burst-crash leak). The full render is persisted too (for hydration + the full-res develop);
    /// it is simply not decoded into memory on load.
    @discardableResult
    func putUndecided(original: CGImage, render: CGImage, faces: [FaceRecord]) throws -> UUID {
        let id = UUID()
        let contentKey = SymmetricKey(size: .bits256)
        let originalName = "\(id).orig.enc"
        let renderName = "\(id).render.enc"
        let thumbName = "\(id).thumb.enc"
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodePNG(original), with: contentKey),
                        name: originalName)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(render), with: contentKey),
                        name: renderName)
        let thumb = Self.thumbnail(of: render)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(thumb), with: contentKey),
                        name: thumbName)
        let now = Date()
        let order = PocketOrder.appendOrder(
            after: (try journal.load()).map(\.effectiveOrder), now: now.timeIntervalSince1970)
        let record = PocketRecord(
            id: id, state: .undecided, createdAt: now, decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: try BlobCrypto.wrap(contentKey, under: storeKey),
            originalBlob: originalName, renderBlob: renderName, thumbnailBlob: thumbName,
            faces: faces, displayOrder: order)
        try journal.upsert(record)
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
                                  displayOrder: record.effectiveOrder)
            }
    }

    /// Decrypt an item's FULL-RES obscured render on demand (wave-lazy-render — the hydration load). Symmetric
    /// to `decryptOriginal`: the session calls this to bring a frame's full render into memory when it enters the
    /// inspect hydration window, and drops the in-memory copy when it leaves (the disk pocket still holds it, so
    /// dehydrate writes nothing). The render is the OBSCURED image (never the raw original — privacy / fail-
    /// closed). Throws loud if the blob is missing / the key is gone (e.g. a shred raced the load); the caller
    /// then shows the thumbnail placeholder, never the original.
    func decryptRender(_ id: UUID) throws -> CGImage {
        guard let record = try journal.load().first(where: { $0.id == id }) else {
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
        guard var record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        record.displayOrder = order
        try journal.upsert(record)
    }

    func stamp(_ id: UUID) throws { try setState(id, .stamped, decidedAt: Date()) }
    func unstamp(_ id: UUID) throws { try setState(id, .undecided, decidedAt: nil) }

    /// Crypto-shred: drop the journal record (its wrapped content key with it),
    /// then delete the now-unrecoverable blob files (original, render, and the thumbnail).
    func shred(_ id: UUID) throws {
        guard let record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        try journal.remove(id)
        try blobs.delete(name: record.originalBlob)
        try blobs.delete(name: record.renderBlob)
        if let thumbBlob = record.thumbnailBlob { try blobs.delete(name: thumbBlob) }
    }

    private func setState(_ id: UUID, _ state: PocketState, decidedAt: Date?) throws {
        guard var record = try journal.load().first(where: { $0.id == id }) else {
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
    func update(_ id: UUID, render: CGImage, faces: [FaceRecord]) throws {
        guard var record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(render), with: key), name: record.renderBlob)
        let thumbName = record.thumbnailBlob ?? "\(id).thumb.enc"
        let thumb = Self.thumbnail(of: render)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(thumb), with: key), name: thumbName)
        record.thumbnailBlob = thumbName
        record.faces = faces
        try journal.upsert(record)
    }

    /// Decrypt an item's original on demand (for re-review / manual face-fix).
    func decryptOriginal(_ id: UUID) throws -> CGImage {
        guard let record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        return try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.originalBlob), with: key))
    }

    /// Switch off the Light Table: write each stamped item's render to Photos and
    /// crypto-shred its original; leave undecided items in place. Journaled and
    /// idempotent — `savedToPhotos` is persisted before the shred, so a re-run after
    /// an interruption neither saves twice nor loses a frame.
    func commit(using saver: PhotoSaving) async throws {
        for record in try journal.load() where record.state == .stamped {
            if !record.savedToPhotos {
                let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
                let render = try ImageCodec.decode(
                    try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
                try await saver.save(render)
                var updated = record
                updated.savedToPhotos = true
                try journal.upsert(updated)     // persist "saved" BEFORE shredding
            }
            try shred(record.id)
        }
    }

    /// Verify the pocket on launch: prune records whose blobs vanished, and delete
    /// orphan blob files with no record. The pocket persists — it is not emptied.
    func reconcile() throws {
        let records = try journal.load()
        var kept: [PocketRecord] = []
        for record in records {
            // The original + render blobs are load-bearing (the original is needed to re-review, the render to
            // develop + hydrate); a record missing either is pruned. The thumbnail blob is NOT load-bearing — a
            // legacy or thumbnail-lost record re-derives its thumbnail from the render on load — so its absence
            // does not prune the record.
            if blobs.exists(name: record.originalBlob) && blobs.exists(name: record.renderBlob) {
                kept.append(record)
            } else {
                try blobs.delete(name: record.originalBlob)
                try blobs.delete(name: record.renderBlob)
                if let thumbBlob = record.thumbnailBlob { try blobs.delete(name: thumbBlob) }
            }
        }
        if kept.count != records.count { try journal.save(kept) }

        let referenced = Set(kept.flatMap { [$0.originalBlob, $0.renderBlob] + ($0.thumbnailBlob.map { [$0] } ?? []) })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".enc") && name != "journal.enc"
            && !referenced.contains(name) {
            try blobs.delete(name: name)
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
}
