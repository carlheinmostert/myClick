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

    /// Persist a captured frame as an undecided pocket item. Returns its id. The new capture lands at the END
    /// of the strip order (`displayOrder`, issue #153 item 2) — just past the latest item present — so a fresh
    /// shot always appends, and a reopen restores the same order the user curated.
    @discardableResult
    func putUndecided(original: CGImage, render: CGImage, faces: [FaceRecord]) throws -> UUID {
        let id = UUID()
        let contentKey = SymmetricKey(size: .bits256)
        let originalName = "\(id).orig.enc"
        let renderName = "\(id).render.enc"
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodePNG(original), with: contentKey),
                        name: originalName)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(render), with: contentKey),
                        name: renderName)
        let now = Date()
        let order = PocketOrder.appendOrder(
            after: (try journal.load()).map(\.effectiveOrder), now: now.timeIntervalSince1970)
        let record = PocketRecord(
            id: id, state: .undecided, createdAt: now, decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: try BlobCrypto.wrap(contentKey, under: storeKey),
            originalBlob: originalName, renderBlob: renderName, faces: faces, displayOrder: order)
        try journal.upsert(record)
        return id
    }

    /// Every item, decrypting only the (cheap) render for display, RETURNED IN STRIP ORDER (issue #153 item 2):
    /// sorted by `effectiveOrder` (the persisted `displayOrder`, or `createdAt` for legacy unkeyed records) so
    /// the surface mounts the strip exactly as the user last curated it. The resolved order is surfaced on each
    /// `PocketItem` so the session can splice without re-reading the disk. Read-only — legacy items keep their
    /// nil key on disk until their FIRST order write (`setOrder`) migrates them lazily.
    func loadAll() throws -> [PocketItem] {
        try journal.load()
            .sorted { $0.effectiveOrder < $1.effectiveOrder }
            .map { record in
                let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
                let render = try ImageCodec.decode(
                    try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
                return PocketItem(id: record.id, render: render, state: record.state,
                                  createdAt: record.createdAt, faces: record.faces,
                                  displayOrder: record.effectiveOrder)
            }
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
    /// then delete the now-unrecoverable blob files.
    func shred(_ id: UUID) throws {
        guard let record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        try journal.remove(id)
        try blobs.delete(name: record.originalBlob)
        try blobs.delete(name: record.renderBlob)
    }

    private func setState(_ id: UUID, _ state: PocketState, decidedAt: Date?) throws {
        guard var record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        record.state = state
        record.decidedAt = decidedAt
        try journal.upsert(record)
    }

    /// Replace an item's cached render and face metadata after a manual face-fix.
    /// The original is unchanged; the render is re-encrypted under the same content key.
    func update(_ id: UUID, render: CGImage, faces: [FaceRecord]) throws {
        guard var record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(render), with: key), name: record.renderBlob)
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
            if blobs.exists(name: record.originalBlob) && blobs.exists(name: record.renderBlob) {
                kept.append(record)
            } else {
                try blobs.delete(name: record.originalBlob)
                try blobs.delete(name: record.renderBlob)
            }
        }
        if kept.count != records.count { try journal.save(kept) }

        let referenced = Set(kept.flatMap { [$0.originalBlob, $0.renderBlob] })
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

/// A pocket item as the UI consumes it: the decrypted render for display, plus the
/// metadata needed to re-review. The original is decrypted on demand, never eagerly.
/// `displayOrder` is the resolved strip-order key (issue #153 item 2) — the persisted value or the legacy
/// `createdAt` fallback — so the session sorts and splices without re-reading the journal.
struct PocketItem: Identifiable {
    let id: UUID
    let render: CGImage
    let state: PocketState
    let createdAt: Date
    let faces: [FaceRecord]
    var displayOrder: Double
}
