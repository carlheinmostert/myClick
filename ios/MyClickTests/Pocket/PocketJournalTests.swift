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

    private func record(_ id: UUID) -> PocketRecord {
        PocketRecord(id: id, state: .undecided, createdAt: Date(timeIntervalSince1970: 100),
                     decidedAt: nil, savedToPhotos: false,
                     wrappedContentKey: Data([9, 9, 9]),
                     originalBlob: "\(id).orig", renderBlob: "\(id).render", faces: [])
    }

    func test_emptyJournal_loadsEmpty() throws {
        let journal = PocketJournal(url: dir.appendingPathComponent("journal.enc"), storeKey: storeKey)
        XCTAssertEqual(try journal.load().count, 0)
    }

    func test_upsertThenReload_persistsRecord() throws {
        let url = dir.appendingPathComponent("journal.enc")
        let id = UUID()
        try PocketJournal(url: url, storeKey: storeKey).upsert(record(id))
        let reloaded = try PocketJournal(url: url, storeKey: storeKey).load()
        XCTAssertEqual(reloaded.map(\.id), [id])
    }

    func test_journalFile_isEncrypted() throws {
        let url = dir.appendingPathComponent("journal.enc")
        try PocketJournal(url: url, storeKey: storeKey).upsert(record(UUID()))
        let raw = try Data(contentsOf: url)
        XCTAssertNil(String(data: raw, encoding: .utf8)?.range(of: ".orig"))   // not plaintext
    }

    func test_remove_dropsRecord() throws {
        let url = dir.appendingPathComponent("journal.enc")
        let id = UUID()
        let journal = PocketJournal(url: url, storeKey: storeKey)
        try journal.upsert(record(id))
        try journal.remove(id)
        XCTAssertEqual(try PocketJournal(url: url, storeKey: storeKey).load().count, 0)
    }
}
