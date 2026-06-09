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
struct PocketRecord: Codable, Equatable, Identifiable {
    let id: UUID
    var state: PocketState
    let createdAt: Date
    var decidedAt: Date?
    var savedToPhotos: Bool
    let wrappedContentKey: Data
    let originalBlob: String
    let renderBlob: String
    var faces: [FaceRecord]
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
