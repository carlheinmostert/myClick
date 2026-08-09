import XCTest
import CoreGraphics
import CryptoKit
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

    func test_sealableStill_preservesStyleAndDoFMetadata() throws {
        let store = try makeStore()
        let render = solid(24, 180)
        let id = try store.putUndecided(
            original: solid(24, 40),
            render: render,
            faces: [],
            styleToken: "mosaic.square"
        )
        try store.update(id, render: render, faces: [],
                         styleToken: "mosaic.square", dof: true)

        let reviewed = try store.sealableReviewedCopy(for: id)
        guard case let .image(jpeg, faces, styleToken, dof) = reviewed else {
            return XCTFail("expected still sealable copy")
        }
        XCTAssertFalse(jpeg.isEmpty)
        XCTAssertTrue(faces.isEmpty)
        XCTAssertEqual(styleToken, "mosaic.square")
        XCTAssertTrue(dof)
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
        // Rewrite the item's sidecar (ADR-0008) with no thumbnail blob ref — the legacy shape.
        let journal = PocketJournal(directory: dir, storeKey: try key.storeKey())
        var record = try XCTUnwrap(try journal.loadOne(id))
        record.thumbnailBlob = nil
        try journal.upsert(record)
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

    // MARK: - migration off the monolithic journal (ADR-0008 §Migration)

    func test_init_migratesLegacyJournal_toSidecars_itemsLoadIdentically() throws {
        // Build a real store (blobs + sidecars), then collapse it back into the legacy `journal.enc` shape and
        // remove the sidecars — exactly the on-disk state a pre-ADR-0008 device holds. A fresh store over that
        // directory must migrate on init: write one sidecar per record, delete `journal.enc`, and load the same
        // items (same ids, same order) backed by the same blobs.
        let key = InMemoryStoreKeyProvider()
        let seed = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let a = try seed.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        let b = try seed.putUndecided(original: solid(8, 3), render: solid(8, 4), faces: [])
        let beforeIDs = try seed.loadAll().map(\.id)               // [a, b], the curated order

        // Collapse sidecars -> legacy journal.enc, then delete the sidecars (simulate the old format).
        let storeKey = try key.storeKey()
        let records = try PocketJournal(directory: dir, storeKey: storeKey).load()
        let legacyPlain = try JSONEncoder().encode(records)
        try BlobCrypto.seal(legacyPlain, with: storeKey).write(to: dir.appendingPathComponent("journal.enc"))
        for id in [a, b] {
            try FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).meta.enc"))
        }

        // Fresh store -> init runs the migration.
        let migrated = try EncryptedPocketStore(directory: dir, keyProvider: key)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("journal.enc").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(a).meta.enc").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(b).meta.enc").path))
        XCTAssertEqual(try migrated.loadAll().map(\.id), beforeIDs)   // same items, same order
        XCTAssertEqual(try migrated.decryptRender(a).width, 8)        // blobs still recoverable post-migration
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

        // Strip BOTH order keys on disk (legacy state) and back-date `older` so createdAt orders them. Each
        // edit rewrites that item's own sidecar (ADR-0008).
        let journal = PocketJournal(directory: dir, storeKey: try key.storeKey())
        var olderRecord = backdated(try XCTUnwrap(try journal.loadOne(older)), to: Date(timeIntervalSince1970: 1))
        olderRecord.displayOrder = nil
        try journal.upsert(olderRecord)
        var newerRecord = backdated(try XCTUnwrap(try journal.loadOne(newer)), to: Date(timeIntervalSince1970: 2))
        newerRecord.displayOrder = nil
        try journal.upsert(newerRecord)

        // Legacy load sorts by createdAt.
        XCTAssertEqual(try store.loadAll().map(\.id), [older, newer])

        // First order write migrates: `newer` spliced before `older` now persists ahead of it.
        try store.setOrder(newer, 0.5)   // below `older`'s createdAt fallback (1.0)
        XCTAssertEqual(try store.loadAll().map(\.id), [newer, older])
        // And the migrated record now carries a concrete key on disk.
        let migrated = try XCTUnwrap(try journal.loadOne(newer))
        XCTAssertEqual(migrated.displayOrder, 0.5)
    }

    /// Rebuild a record with a different createdAt (createdAt is `let`, so we round-trip the fields).
    private func backdated(_ r: PocketRecord, to date: Date) -> PocketRecord {
        PocketRecord(id: r.id, state: r.state, createdAt: date, decidedAt: r.decidedAt,
                     savedToPhotos: r.savedToPhotos, wrappedContentKey: r.wrappedContentKey,
                     originalBlob: r.originalBlob, renderBlob: r.renderBlob,
                     thumbnailBlob: r.thumbnailBlob, faces: r.faces,
                     displayOrder: r.displayOrder)
    }
    func test_putUndecidedReceipt_matchesCommittedItemMetadata() throws {
        let store = try makeStore()
        let clickIDs = [UUID(), UUID()]
        let receipt = try store.putUndecidedWithReceipt(
            original: solid(16, 50), render: solid(16, 200), faces: [],
            mode: ProvenanceStamp.Mode.import.rawValue, clickRefs: clickIDs,
            styleToken: ObscureStyle.sticker(.heart).token)

        let committed = try XCTUnwrap(store.loadAll().first)
        XCTAssertEqual(receipt.id, committed.id)
        XCTAssertEqual(receipt.createdAt, committed.createdAt)
        XCTAssertEqual(receipt.displayOrder, committed.displayOrder)
        XCTAssertEqual(receipt.mode, committed.mode)
        XCTAssertEqual(receipt.clickRefs, committed.clickRefs)
        XCTAssertEqual(receipt.styleToken, committed.styleToken)
    }

    // MARK: - Sealed Pass-1 timelines (the sweep-cadence replay's input)

    /// THE PREMISE THE SWEEP-CADENCE REPLAY RESTS ON, checked mechanically rather than by reading the code:
    /// sealing a render does NOT discard a track's per-frame observations. If `setVideoRender` ever started
    /// storing only the whole-clip verdicts, the replay would silently have nothing to replay — and its
    /// report would read as "no faces are ever lost", the most misleading possible failure.
    func test_sealedVideoTimelines_returnPerFrameObservations_afterASealAndAReopen() throws {
        // ONE key across both instances — `InMemoryStoreKeyProvider()` mints a fresh random key per instance,
        // so a reopen with the default provider cannot decrypt what the first instance wrote.
        let key = SymmetricKey(size: .bits256)
        let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider(key: key))
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                             placeholderThumbnail: solid(8, 1))
        let observations = [3, 4, 9].map {
            VideoTrackObservation(frameIndex: $0, rect: CGRect(x: 10, y: 20, width: 31, height: 39),
                                  isMatch: false, similarity: 0.1, personID: nil, personName: nil,
                                  associationAmbiguous: false)
        }
        let timeline = VideoTrackTimeline(tracks: [
            VideoTrack(id: UUID(), observations: observations, personID: nil, personName: nil, verdict: .obscure),
        ])
        try store.setVideoRender(id: id, renderMovie: Data(repeating: 2, count: 64),
                                 posterRender: solid(8, 2), faces: [], videoTracks: timeline)

        // A SECOND store over the same directory, so this reads what is actually on disk rather than
        // anything the writing instance might still be holding.
        let reopened = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider(key: key))
        let sealed = try reopened.sealedVideoTimelines()
        XCTAssertEqual(sealed.count, 1)
        XCTAssertEqual(sealed.first?.id, id)
        XCTAssertEqual(sealed.first?.timeline.tracks.first?.observations.map(\.frameIndex), [3, 4, 9],
                       "the per-frame observations must survive the seal — the whole replay reads them")
        XCTAssertEqual(sealed.first?.timeline.tracks.first?.observations.first?.rect.width, 31,
                       "and each observation must keep its box, which is where the face width comes from")
    }

    /// Stills, and a video whose Pass 1 has not finished, carry no timeline and must be absent rather than
    /// present-with-nothing — a caller counts clips it can actually replay.
    func test_sealedVideoTimelines_omitsStillsAndUnrenderedVideo() throws {
        let store = try makeStore()
        _ = try store.putUndecided(original: solid(16, 50), render: solid(16, 200), faces: [])
        _ = try store.putRenderingVideo(originalMovie: Data(repeating: 3, count: 16),
                                        placeholderThumbnail: solid(8, 1))
        XCTAssertTrue(try store.sealedVideoTimelines().isEmpty)
    }

    func test_sealableReviewedCopy_rejectsUnrenderedVideoForStream() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data([0, 1, 2, 3, 4, 5, 6, 7]),
                                             placeholderThumbnail: solid(8, 1))
        XCTAssertThrowsError(try store.sealableReviewedCopy(for: id)) { error in
            XCTAssertEqual(error as? StoreError, .streamVideoPublicationBlocked(id))
        }
    }

    func test_sealableReviewedCopy_returnsRenderedVideoMovie() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 9, count: 32),
                                             placeholderThumbnail: solid(8, 1))
        let movie = Data(repeating: 7, count: 64)
        let timeline = VideoTrackTimeline(tracks: [])
        try store.setVideoRender(id: id, renderMovie: movie, posterRender: solid(8, 2),
                                 faces: [], videoTracks: timeline)
        let reviewed = try store.sealableReviewedCopy(for: id)
        guard case let .video(outMovie, faces, outTimeline) = reviewed else {
            return XCTFail("expected video sealable copy")
        }
        XCTAssertEqual(outMovie, movie)
        XCTAssertTrue(faces.isEmpty)
        XCTAssertEqual(outTimeline, timeline)
    }

    // MARK: - §11.2.3 Live aggregate sealable copy (both-or-nothing)

    func test_sealableReviewedCopy_returnsLiveAggregate_forRenderedLivePhoto() throws {
        let store = try makeStore()
        // A rendered LIVE item: original movie + render movie + obscured poster all present.
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 3, count: 32),
                                             placeholderThumbnail: solid(8, 1), isLivePhoto: true)
        let movie = Data(repeating: 8, count: 128)
        let timeline = VideoTrackTimeline(tracks: [])
        try store.setVideoRender(id: id, renderMovie: movie, posterRender: solid(16, 220),
                                 faces: [], videoTracks: timeline)

        let reviewed = try store.sealableReviewedCopy(for: id)
        guard case let .live(still, outMovie, faces, outTimeline, contentID, ts, tv, _, _) = reviewed else {
            return XCTFail("expected live sealable copy")
        }
        XCTAssertEqual(outMovie, movie, "the obscured render movie rides verbatim (never the poster)")
        XCTAssertFalse(still.isEmpty, "the obscured key still JPEG is produced from the render poster")
        XCTAssertTrue(faces.isEmpty)
        XCTAssertEqual(outTimeline, timeline)
        // A real minted-at-capture content id (not the nil UUID), and the default key-photo => t=0 @ 600.
        XCTAssertNotEqual(contentID, UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)))
        XCTAssertEqual(ts, 600)
        XCTAssertEqual(tv, 0)
    }

    func test_sealableReviewedCopy_blocksIncompleteLivePair_withLiveError_notVideoError() throws {
        let store = try makeStore()
        // A LIVE item whose render movie was never produced (.rendering) — an incomplete pair. It must fail
        // CLOSED with the Live-specific error, NEVER the video block and NEVER a still-only fallback.
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 3, count: 16),
                                             placeholderThumbnail: solid(8, 1), isLivePhoto: true)
        XCTAssertThrowsError(try store.sealableReviewedCopy(for: id)) { error in
            XCTAssertEqual(error as? StoreError, .streamLiveAggregateIncomplete(id))
        }
    }

}
