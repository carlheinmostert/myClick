import Foundation
import CryptoKit
import CoreGraphics

/// A persisted face decision, mirroring ReviewFace so a stored frame re-reviews
/// identically to the live path. CGRect is Codable via Foundation.
struct FaceRecord: Codable, Equatable {
    var rect: CGRect
    var isMatch: Bool
    var isHidden: Bool
    var source: String      // "detected" | "manual"
    var shape: String       // "rect" | ...
}

/// One pocket item's metadata. Holds the wrapped content key — removing the record
/// is the crypto-shred (the key is gone, the blobs become unrecoverable).
///
/// `displayOrder` is the persistent STRIP ORDER (issue #153 item 2 — Carl: "users curate by splicing; order
/// must survive reopen"). It is privacy-inert review-UX metadata that rides INSIDE this already-encrypted
/// journal — no biometric, no key, no lane, no state; it crosses no device boundary and changes nothing the
/// server can see (the protocol-first step confirmed it is out of scope for PROTOCOL.md and belongs in the
/// app-domain data model). It is OPTIONAL so legacy journals written before this key decode cleanly: a nil
/// `displayOrder` is a legacy item, sorted by `createdAt` and assigned a key lazily on its first order write.
/// The order space IS the `createdAt` timestamp space — appends land just after the latest, splices at the
/// midpoint between neighbours — so keyed (new) and unkeyed (legacy) records compare in one total order.
struct PocketRecord: Codable, Equatable, Identifiable {
    let id: UUID
    var state: PocketState
    let createdAt: Date
    var decidedAt: Date?
    var savedToPhotos: Bool
    let wrappedContentKey: Data
    let originalBlob: String
    let renderBlob: String
    /// The encrypted SMALL-THUMBNAIL blob (wave-lazy-render). Generated cheaply at persist time so `loadAll`
    /// brings in thumbnails only — never the full 12-megapixel render for every frame (the burst-crash leak).
    /// OPTIONAL so legacy journals written before thumbnails existed decode cleanly: a nil `thumbnailBlob` is a
    /// legacy record whose thumbnail `loadAll` derives on the fly by downscaling the full render blob (a
    /// one-time cost per legacy item, paid on load, not held).
    var thumbnailBlob: String? = nil
    var faces: [FaceRecord]
    var displayOrder: Double? = nil

    /// The record's effective position in the strip's total order: its persisted `displayOrder` if keyed, else
    /// its `createdAt` timestamp (the legacy fallback). Because new keys are minted in the SAME timestamp space
    /// (`PocketOrder`), keyed and unkeyed records sort in one consistent order with no misordering at the seam.
    var effectiveOrder: Double { displayOrder ?? createdAt.timeIntervalSince1970 }
}

enum PocketState: String, Codable { case undecided, stamped }

/// The encrypted journal file. Whole-file AES-GCM under the store key; rewritten on
/// every mutation (the pocket is small — tens of items, not thousands).
struct PocketJournal {
    let url: URL
    let storeKey: SymmetricKey

    func load() throws -> [PocketRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let ciphertext = try Data(contentsOf: url)
        let plaintext = try BlobCrypto.open(ciphertext, with: storeKey)
        do { return try JSONDecoder().decode([PocketRecord].self, from: plaintext) }
        catch { throw StoreError.journalCorrupt }
    }

    func save(_ records: [PocketRecord]) throws {
        let plaintext = try JSONEncoder().encode(records)
        let ciphertext = try BlobCrypto.seal(plaintext, with: storeKey)
        try ciphertext.write(to: url, options: [.atomic, .completeFileProtection])
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try u.setResourceValues(values)
    }

    func upsert(_ record: PocketRecord) throws {
        var records = try load()
        if let i = records.firstIndex(where: { $0.id == record.id }) { records[i] = record }
        else { records.append(record) }
        try save(records)
    }

    func remove(_ id: UUID) throws {
        try save(try load().filter { $0.id != id })
    }
}

/// The strip-order arithmetic (issue #153 item 2). The order space is the `createdAt` TIMESTAMP space, so legacy
/// unkeyed records (sorted by `createdAt`) and new keyed records compare in one total order with no seam. Pure
/// math — no I/O — so the store delegates to it and the layout tests pin it.
enum PocketOrder {
    /// The gap left after the latest existing order when APPENDING a fresh capture, in the timestamp space.
    /// One second is wide relative to any midpoint-splice resolution we need within a single review session.
    static let appendStride: Double = 1.0

    /// The order for a new END-OF-STRIP append: just past the largest effective order present (or, on an empty
    /// pocket, the supplied `now` so a first capture sits at "now" in the shared timestamp space). `existing`
    /// is every current record's effective order.
    static func appendOrder(after existing: [Double], now: Double) -> Double {
        (existing.max() ?? now) + appendStride
    }

    /// The order that SPLICES strictly between `lower` and `upper` (the midpoint). Used when a take-back inserts
    /// a returning print between two neighbours in the strip. When there is no neighbour on a side the caller
    /// passes `nil`, and we step a full stride off the present one so the splice lands just outside it:
    ///   - both nil (empty strip)  -> `fallback` (the centre's own order, or `now`)
    ///   - only `lower`            -> `lower + appendStride`  (splice after the last item)
    ///   - only `upper`            -> `upper - appendStride`  (splice before the first item)
    ///   - both present            -> `(lower + upper) / 2`   (dead between the neighbours)
    static func spliceOrder(between lower: Double?, and upper: Double?, fallback: Double) -> Double {
        switch (lower, upper) {
        case let (l?, u?): return (l + u) / 2
        case let (l?, nil): return l + appendStride
        case let (nil, u?): return u - appendStride
        case (nil, nil): return fallback
        }
    }
}
