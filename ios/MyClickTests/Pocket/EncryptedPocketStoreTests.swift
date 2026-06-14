import XCTest
import CoreGraphics
@testable import MyClick

final class EncryptedPocketStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pocket-store-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side, space: cs,
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func makeStore() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
    }

    func test_putUndecided_thenLoadAll_returnsThumbnailAndState() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(16, 50), render: solid(16, 200), faces: [])
        let items = try store.loadAll()
        XCTAssertEqual(items.map(\.id), [id])
        XCTAssertEqual(items.first?.state, .undecided)
        // loadAll brings in THUMBNAILS only (wave-lazy-render); these 16px renders are under the 512 cap so the
        // thumbnail is the render unchanged — its width tracks the render.
        XCTAssertEqual(items.first?.thumbnail.width, 16)
    }

    func test_loadAll_bringsThumbnailsNotFullRenders_forLargeImages() throws {
        // The burst-crash fix (wave-lazy-render): loadAll must NOT decode the full render into memory — it brings
        // a small thumbnail (longest side <= the cap) regardless of how large the render is. decryptRender brings
        // the full-res render on demand.
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(2000, 50), render: solid(2000, 200), faces: [])
        let item = try store.loadAll().first { $0.id == id }
        XCTAssertNotNil(item)
        // The loaded thumbnail is bounded to the cap (2000px render -> 512px thumbnail).
        XCTAssertLessThanOrEqual(max(item!.thumbnail.width, item!.thumbnail.height),
                                 EncryptedPocketStore.thumbnailMaxDimension)
        // The full render is recoverable on demand at its original size.
        XCTAssertEqual(try store.decryptRender(id).width, 2000)
    }

    func test_decryptRender_returnsFullResObscuredRender() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(30, 90), render: solid(40, 200), faces: [])
        let render = try store.decryptRender(id)
        XCTAssertEqual(render.width, 40)         // the persisted render's full extent, not the original's
        XCTAssertEqual(render.height, 40)
    }

    func test_decryptRender_afterShred_throws() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        try store.shred(id)
        XCTAssertThrowsError(try store.decryptRender(id))   // record + key gone
    }

    func test_legacyRecordWithoutThumbnailBlob_derivesThumbnailOnLoad() throws {
        // A journal written before thumbnail blobs existed (thumbnailBlob == nil) must still load: loadAll derives
        // the thumbnail from the full render once, on the fly. We simulate the legacy state by stripping the
        // thumbnail blob ref from the journal (the blob file may linger; reconcile would prune it, but loadAll
        // tolerates its absence either way).
        let key = InMemoryStoreKeyProvider()
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try store.putUndecided(original: solid(16, 1), render: solid(16, 2), faces: [])
        let journalURL = dir.appendingPathComponent("journal.enc")
        let journal = PocketJournal(url: journalURL, storeKey: try key.storeKey())
        var records = try journal.load()
        for i in records.indices { records[i].thumbnailBlob = nil }
        try journal.save(records)
        let item = try store.loadAll().first { $0.id == id }
        XCTAssertEqual(item?.thumbnail.width, 16)        // derived from the render
    }

    func test_undecided_survivesAcrossStoreInstances() throws {
        // Share ONE key provider so the second instance can decrypt the first's journal
        // (the InMemory provider mints a fresh key per instance, so reuse the instance).
        let key = InMemoryStoreKeyProvider()
        let a = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try a.putUndecided(original: solid(8, 10), render: solid(8, 20), faces: [])
        let b = try EncryptedPocketStore(directory: dir, keyProvider: key)
        XCTAssertEqual(try b.loadAll().map(\.id), [id])   // persisted across instances
    }

    func test_stamp_thenLoadAll_showsStamped_andUnstampReverts() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        try store.stamp(id)
        XCTAssertEqual(try store.loadAll().first?.state, .stamped)
        try store.unstamp(id)
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
    }

    func test_shred_removesItem_andOriginalIsUnrecoverable() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        try store.shred(id)
        XCTAssertEqual(try store.loadAll().count, 0)
        XCTAssertThrowsError(try store.decryptOriginal(id))   // key gone
    }

    func test_decryptOriginal_returnsTheStoredOriginal() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(20, 90), render: solid(20, 200), faces: [])
        let original = try store.decryptOriginal(id)
        XCTAssertEqual(original.width, 20)
        XCTAssertEqual(original.height, 20)
    }

    // MARK: - persistent strip order (issue #153 item 2)

    func test_putUndecided_assignsAscendingOrder_andLoadAllReturnsInOrder() throws {
        // Three captures append at the end of the strip order; loadAll returns them sorted by displayOrder,
        // which here is capture order (each new one lands past the last).
        let store = try makeStore()
        let a = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        let b = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        let c = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        let items = try store.loadAll()
        XCTAssertEqual(items.map(\.id), [a, b, c])                       // ordered
        let orders = items.map(\.displayOrder)
        XCTAssertLessThan(orders[0], orders[1])                          // strictly ascending
        XCTAssertLessThan(orders[1], orders[2])
    }

    func test_setOrder_splicesItemBetweenNeighbours_andSurvivesReload() throws {
        // Splice the third capture between the first two by writing a midpoint order; a fresh store instance
        // over the same key sees the curated order (it survives a reopen).
        let key = InMemoryStoreKeyProvider()
        let a = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id1 = try a.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        let id2 = try a.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        let id3 = try a.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        let items = try a.loadAll()
        let o1 = items.first { $0.id == id1 }!.displayOrder
        let o2 = items.first { $0.id == id2 }!.displayOrder
        try a.setOrder(id3, PocketOrder.spliceOrder(between: o1, and: o2, fallback: o1))

        let b = try EncryptedPocketStore(directory: dir, keyProvider: key)
        XCTAssertEqual(try b.loadAll().map(\.id), [id1, id3, id2])       // id3 spliced between id1 and id2
    }

    func test_legacyRecordWithoutOrder_sortsByCreatedAt_andMigratesOnFirstWrite() throws {
        // A journal written before displayOrder existed (records with nil order) must load by createdAt, then
        // get a concrete key lazily on its first order write. We simulate the legacy state by writing records
        // with nil displayOrder straight to the journal, then verifying load order and migration.
        let key = InMemoryStoreKeyProvider()
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        // Two real items so blobs exist (loadAll decrypts the render blob).
        let older = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        let newer = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])

        // Strip BOTH order keys on disk (legacy state) and back-date `older` so createdAt orders them.
        let journalURL = dir.appendingPathComponent("journal.enc")
        let journal = PocketJournal(url: journalURL, storeKey: try key.storeKey())
        var records = try journal.load()
        for i in records.indices {
            records[i].displayOrder = nil
        }
        if let oi = records.firstIndex(where: { $0.id == older }) {
            records[oi] = backdated(records[oi], to: Date(timeIntervalSince1970: 1))
        }
        if let ni = records.firstIndex(where: { $0.id == newer }) {
            records[ni] = backdated(records[ni], to: Date(timeIntervalSince1970: 2))
        }
        try journal.save(records)

        // Legacy load sorts by createdAt.
        XCTAssertEqual(try store.loadAll().map(\.id), [older, newer])

        // First order write migrates: `newer` spliced before `older` now persists ahead of it.
        try store.setOrder(newer, 0.5)   // below `older`'s createdAt fallback (1.0)
        XCTAssertEqual(try store.loadAll().map(\.id), [newer, older])
        // And the migrated record now carries a concrete key on disk.
        let migrated = try journal.load().first { $0.id == newer }!
        XCTAssertEqual(migrated.displayOrder, 0.5)
    }

    /// Rebuild a record with a different createdAt (createdAt is `let`, so we round-trip the fields).
    private func backdated(_ r: PocketRecord, to date: Date) -> PocketRecord {
        PocketRecord(id: r.id, state: r.state, createdAt: date, decidedAt: r.decidedAt,
                     savedToPhotos: r.savedToPhotos, wrappedContentKey: r.wrappedContentKey,
                     originalBlob: r.originalBlob, renderBlob: r.renderBlob, faces: r.faces,
                     displayOrder: r.displayOrder)
    }
}
