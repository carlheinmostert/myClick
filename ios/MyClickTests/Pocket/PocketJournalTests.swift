import XCTest
import CryptoKit
@testable import MyClick

final class PocketJournalTests: XCTestCase {
    private var dir: URL!
    private let storeKey = SymmetricKey(size: .bits256)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("journal-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func journal() -> PocketJournal { PocketJournal(directory: dir, storeKey: storeKey) }

    private func record(_ id: UUID) -> PocketRecord {
        PocketRecord(id: id, state: .undecided, createdAt: Date(timeIntervalSince1970: 100),
                     decidedAt: nil, savedToPhotos: false,
                     wrappedContentKey: Data([9, 9, 9]),
                     originalBlob: "\(id).orig", renderBlob: "\(id).render", faces: [])
    }

    func test_emptyJournal_loadsEmpty() throws {
        XCTAssertEqual(try journal().load().count, 0)
    }

    func test_upsertThenReload_persistsRecord() throws {
        let id = UUID()
        try journal().upsert(record(id))
        let reloaded = try journal().load()
        XCTAssertEqual(reloaded.map(\.id), [id])
    }

    func test_upsertWritesOneSidecarPerItem() throws {
        // ADR-0008: one `<id>.meta.enc` per item, not one shared `journal.enc`.
        let id = UUID()
        try journal().upsert(record(id))
        let sidecar = dir.appendingPathComponent("\(id).meta.enc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("journal.enc").path))
    }

    func test_loadOne_returnsJustThatItem_orNil() throws {
        let id = UUID()
        try journal().upsert(record(id))
        XCTAssertEqual(try journal().loadOne(id)?.id, id)         // present
        XCTAssertNil(try journal().loadOne(UUID()))               // absent -> nil, not an error
    }

    func test_sidecar_isEncrypted() throws {
        let id = UUID()
        try journal().upsert(record(id))
        let raw = try Data(contentsOf: dir.appendingPathComponent("\(id).meta.enc"))
        XCTAssertNil(String(data: raw, encoding: .utf8)?.range(of: ".orig"))   // not plaintext
    }

    func test_remove_dropsRecord_andDeletesSidecar() throws {
        let id = UUID()
        let j = journal()
        try j.upsert(record(id))
        try j.remove(id)
        XCTAssertEqual(try journal().load().count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(id).meta.enc").path))
    }

    func test_remove_missingSidecar_isIdempotentNoOp() throws {
        XCTAssertNoThrow(try journal().remove(UUID()))            // shredding an already-gone item is fine
    }

    func test_upsertExisting_replacesInPlace_noDuplicate() throws {
        let id = UUID()
        let j = journal()
        try j.upsert(record(id))
        var updated = record(id)
        updated.state = .stamped
        try j.upsert(updated)
        let all = try journal().load()
        XCTAssertEqual(all.count, 1)                              // one sidecar per id, replaced not appended
        XCTAssertEqual(all.first?.state, .stamped)
    }

    // MARK: - Migration off the monolithic journal (ADR-0008 §Migration)

    func test_migration_writesSidecarsPerRecord_andDeletesLegacyJournal() throws {
        // Hand-write a legacy whole-file `journal.enc` (the pre-ADR-0008 format), then migrate.
        let a = record(UUID()), b = record(UUID())
        let plaintext = try JSONEncoder().encode([a, b])
        let ciphertext = try BlobCrypto.seal(plaintext, with: storeKey)
        try ciphertext.write(to: dir.appendingPathComponent("journal.enc"))

        try journal().migrateLegacyJournalIfPresent()

        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("journal.enc").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(a.id).meta.enc").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(b.id).meta.enc").path))
        XCTAssertEqual(Set(try journal().load().map(\.id)), [a.id, b.id])
    }

    func test_migration_noLegacyJournal_isNoOp() throws {
        XCTAssertNoThrow(try journal().migrateLegacyJournalIfPresent())
        XCTAssertEqual(try journal().load().count, 0)
    }

    func test_migration_isIdempotent_skipsExistingSidecars() throws {
        // A sidecar already on disk for one of the legacy ids (a crash mid-migration) must not be clobbered, and
        // the migration must still finish + retire the journal.
        let a = record(UUID()), b = record(UUID())
        try journal().upsert(a)                                   // sidecar for `a` already present
        let plaintext = try JSONEncoder().encode([a, b])
        try BlobCrypto.seal(plaintext, with: storeKey).write(to: dir.appendingPathComponent("journal.enc"))

        try journal().migrateLegacyJournalIfPresent()

        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("journal.enc").path))
        XCTAssertEqual(Set(try journal().load().map(\.id)), [a.id, b.id])
    }

    // MARK: - Unified provenance: mode + clickRefs (optional, legacy-safe)

    func test_modeAndClickRefs_persistAndDecodeRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pj-prov-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = PocketJournal(directory: dir, storeKey: SymmetricKey(size: .bits256))
        let id = UUID()
        let clickA = UUID(); let clickB = UUID()
        let record = PocketRecord(
            id: id, state: .undecided, createdAt: Date(), decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: Data([1, 2, 3]), originalBlob: "\(id).orig.enc",
            renderBlob: "\(id).render.enc", thumbnailBlob: "\(id).thumb.enc",
            faces: [], displayOrder: 1.0, mode: "i", clickRefs: [clickA, clickB])
        try journal.upsert(record)
        let loaded = try XCTUnwrap(journal.loadOne(id))
        XCTAssertEqual(loaded.mode, "i")
        XCTAssertEqual(Set(loaded.clickRefs ?? []), Set([clickA, clickB]))
    }

    func test_legacySidecarWithoutProvenanceFields_decodesWithDefaults() throws {
        // A sidecar JSON written BEFORE these fields existed must decode to nil mode / nil clickRefs.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pj-legacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = SymmetricKey(size: .bits256)
        let journal = PocketJournal(directory: dir, storeKey: key)
        let id = UUID()
        let legacyJSON = """
        {"id":"\(id.uuidString)","state":"undecided","createdAt":0,"savedToPhotos":false,
         "wrappedContentKey":"AQID","originalBlob":"o","renderBlob":"r","faces":[]}
        """
        let ciphertext = try BlobCrypto.seal(Data(legacyJSON.utf8), with: key)
        try ciphertext.write(to: dir.appendingPathComponent("\(id)\(PocketJournal.sidecarSuffix)"))
        let loaded = try XCTUnwrap(journal.loadOne(id))
        XCTAssertNil(loaded.mode)
        XCTAssertNil(loaded.clickRefs)
    }
}
