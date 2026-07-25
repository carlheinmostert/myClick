import XCTest
import CryptoKit
@testable import MyClick

/// PROTOCOL.md §8.22 — the durable on-device USER-STATE store (love, hide, dwell). These tests carry over the
/// love / hide / dwell coverage that used to live on `DisplayCacheViewTimeTests` (the §8.10 display cache),
/// RE-AIMED for the §8.22 posture: the record is KEYED BY THE PUBLICATION and MINTED ON DEMAND — so a write
/// always lands or throws (never a silent no-op), including for a video / Live Photo that is NEVER display-
/// cached. The old FORBIDDEN semantics (a `requireCached` gate, an "uncached photo is skipped" no-op) are gone
/// and are asserted-against here.
@MainActor
final class StreamUserStateStoreTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("userstate-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore() throws -> StreamUserStateStore {
        try StreamUserStateStore(directory: dir, keyProvider: key)
    }
    private func sidecarURL(_ id: BlobID) -> URL { dir.appendingPathComponent("\(id).userstate.enc") }

    // MARK: ViewTime — mints on demand, accumulates, reads back

    func test_freshPublication_hasZeroViewTime() throws {
        let store = try makeStore()
        XCTAssertEqual(store.viewTime(UUID()), 0, "an unmarked publication reads 0 dwell")
    }

    func test_addViewTime_accumulates() throws {
        let store = try makeStore()
        let id = UUID()
        try store.addViewTime(id, delta: 1.5)
        XCTAssertEqual(store.viewTime(id), 1.5, accuracy: 1e-9)
        try store.addViewTime(id, delta: 2.25)
        XCTAssertEqual(store.viewTime(id), 3.75, accuracy: 1e-9, "dwell accumulates across flushes")
    }

    func test_addViewTime_nonPositiveIsNoOp() throws {
        let store = try makeStore()
        let id = UUID()
        try store.addViewTime(id, delta: 0)
        try store.addViewTime(id, delta: -5)
        XCTAssertEqual(store.viewTime(id), 0, "a non-positive delta accrues nothing")
    }

    /// RE-AIMED from `test_addViewTime_uncachedPhotoIsSkipped`: an uncached photo (no display copy) is NOT
    /// skipped — the §8.22 store MINTS a record on demand, so a video / Live / not-yet-warmed still accrues dwell.
    func test_addViewTime_uncachedPhoto_mintsOnDemand() throws {
        let store = try makeStore()
        let id = UUID()   // never display-cached — the exact case the old store dropped
        try store.addViewTime(id, delta: 3)
        XCTAssertEqual(store.viewTime(id), 3, "dwell for an uncached publication MINTS a record — never dropped")
    }

    func test_viewTimes_returnsAllMarkedPublications() throws {
        let store = try makeStore()
        let a = UUID(), b = UUID()
        try store.addViewTime(a, delta: 4)
        try store.addViewTime(b, delta: 1)
        let all = store.viewTimes()
        XCTAssertEqual(all[a], 4)
        XCTAssertEqual(all[b], 1)
    }

    func test_viewTime_survivesAcrossStoreInstances() throws {
        let id = UUID()
        do { try makeStore().addViewTime(id, delta: 7.5) }
        XCTAssertEqual(try makeStore().viewTime(id), 7.5, accuracy: 1e-9, "dwell is durable on disk")
    }

    func test_resetViewTime_zeroesInPlace() throws {
        let store = try makeStore()
        let id = UUID()
        try store.addViewTime(id, delta: 8)
        try store.resetViewTime(id)
        XCTAssertEqual(store.viewTime(id), 0)
    }

    func test_resetAllViewTimes_zeroesEveryRecord() throws {
        let store = try makeStore()
        let a = UUID(), b = UUID(), c = UUID()
        try store.addViewTime(a, delta: 8)
        try store.addViewTime(b, delta: 3)
        try store.setFavourite(c, true)   // c has a record but 0 dwell
        XCTAssertEqual(try store.resetAllViewTimes(), 2, "only the two records with non-zero dwell were zeroed")
        XCTAssertEqual(store.viewTime(a), 0)
        XCTAssertEqual(store.viewTime(b), 0)
    }

    // MARK: Favourite — tri-state, mints on demand

    func test_freshPublication_hasNilFavourite() throws {
        let store = try makeStore()
        XCTAssertNil(store.favourite(UUID()), "an unmarked publication has no explicit choice (nil = auto)")
    }

    func test_setFavourite_triState_setsTrueFalseNil() throws {
        let store = try makeStore()
        let id = UUID()
        try store.setFavourite(id, true)
        XCTAssertEqual(store.favourite(id), true)
        try store.setFavourite(id, false)
        XCTAssertEqual(store.favourite(id), false)
        try store.setFavourite(id, nil)
        XCTAssertNil(store.favourite(id), "cleared back to auto (nil)")
    }

    /// RE-AIMED from `test_setFavourite_uncachedPhotoIsSkipped`: an uncached photo is NOT skipped — a love mints.
    func test_setFavourite_uncachedPhoto_mintsOnDemand() throws {
        let store = try makeStore()
        let id = UUID()
        try store.setFavourite(id, true)
        XCTAssertEqual(store.favourite(id), true, "a love on an uncached publication MINTS a record — never dropped")
    }

    /// RE-AIMED from `test_setFavourite_requireCached_throwsWhenUncached`: there is NO `requireCached` gate any
    /// more (it was the forbidden reading — a banner where a save should be). A love on an uncached publication
    /// persists silently rather than throwing.
    func test_setFavourite_mintsOnDemand_whenUncached_neverThrows() throws {
        let store = try makeStore()
        let id = UUID()
        XCTAssertNoThrow(try store.setFavourite(id, true))
        XCTAssertEqual(store.favourite(id), true)
    }

    /// RE-AIMED from `test_setHiddenFromStream_requireCached_throwsWhenUncached`: no `requireCached`; a hide on
    /// an uncached publication mints and persists.
    func test_setHiddenFromStream_mintsOnDemand_whenUncached_neverThrows() throws {
        let store = try makeStore()
        let id = UUID()
        XCTAssertNoThrow(try store.setHiddenFromStream(id, true))
        XCTAssertTrue(store.hiddenFromStream(id))
    }

    func test_favourites_returnsOnlyExplicitChoices() throws {
        let store = try makeStore()
        let a = UUID(), b = UUID(), c = UUID()
        try store.setFavourite(a, true)
        try store.setFavourite(b, false)
        try store.addViewTime(c, delta: 1)   // c has a record but no explicit choice
        let favs = store.favourites()
        XCTAssertEqual(favs[a], true)
        XCTAssertEqual(favs[b], false)
        XCTAssertNil(favs[c], "a publication with no explicit choice is absent from the favourites map")
        XCTAssertEqual(favs.count, 2)
    }

    func test_favourite_survivesAcrossStoreInstances() throws {
        let id = UUID()
        do { try makeStore().setFavourite(id, true) }
        XCTAssertEqual(try makeStore().favourite(id), true, "the love is durable on disk")
    }

    func test_setFavourite_doesNotChangeViewTime() throws {
        let store = try makeStore()
        let id = UUID()
        try store.addViewTime(id, delta: 4)
        try store.setFavourite(id, true)
        XCTAssertEqual(store.viewTime(id), 4, "a love re-seal leaves dwell intact")
    }

    // MARK: Hidden

    func test_setHiddenFromStream_persistsAndLists() throws {
        let store = try makeStore()
        let id = UUID()
        try store.setHiddenFromStream(id, true)
        XCTAssertTrue(store.hiddenFromStream(id))
        XCTAssertTrue(store.hiddenPhotoIDs().contains(id))
        try store.setHiddenFromStream(id, false)
        XCTAssertFalse(store.hiddenFromStream(id))
        XCTAssertFalse(store.hiddenPhotoIDs().contains(id))
    }

    // MARK: Crypto-shred drops every mark with the record (sidecar-only)

    func test_shred_dropsViewTimeWithTheRecord() throws {
        let store = try makeStore()
        let id = UUID()
        try store.addViewTime(id, delta: 12)
        try store.shred(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecarURL(id).path))
        XCTAssertEqual(store.viewTime(id), 0, "a shredded publication reads back as never-viewed")
        XCTAssertNil(store.viewTimes()[id], "the shredded publication is absent from the dwell map")
    }

    func test_shred_dropsFavouriteWithTheRecord() throws {
        let store = try makeStore()
        let id = UUID()
        try store.setFavourite(id, true)
        try store.shred(id)
        XCTAssertNil(store.favourite(id), "a shredded publication's love is gone (crypto-shredded with the record)")
        XCTAssertNil(store.favourites()[id])
    }

    // MARK: Reconcile — the PUBLICATION'S death (its own reconcile, unfolded root expiry)

    /// RE-AIMED from `test_reconcileExpiry_dropsViewTime`: the assertion survives (an expired mark is shredded);
    /// the mechanism has moved to the user-state store's OWN reconcile, which shreds on the unfolded
    /// `rootExpiresAt` rather than the display cache's folded expiry.
    func test_reconcileExpiry_dropsViewTime() throws {
        let store = try makeStore()
        let id = UUID()
        let past = Date().addingTimeInterval(-60)
        try store.addViewTime(id, delta: 5, rootExpiresAt: past)
        try store.reconcile(livePublicationIDs: [], now: Date())
        XCTAssertEqual(store.viewTime(id), 0, "an expired publication's dwell is shredded with it")
    }

    func test_reconcile_shredsAbsentFromTrustworthyListing() throws {
        let store = try makeStore()
        let live = UUID(), gone = UUID()
        try store.setFavourite(live, true, rootExpiresAt: .distantFuture)
        try store.setFavourite(gone, true, rootExpiresAt: .distantFuture)
        // A trustworthy, non-empty listing that no longer carries `gone` ⇒ its mark is shredded; `live` survives.
        try store.reconcile(livePublicationIDs: [live], now: Date())
        XCTAssertEqual(store.favourite(live), true, "a still-live publication keeps its love")
        XCTAssertNil(store.favourite(gone), "a retracted publication's love is shredded")
    }

    func test_reconcile_nilLiveSet_neverAbsentShreds() throws {
        let store = try makeStore()
        let id = UUID()
        try store.setFavourite(id, true, rootExpiresAt: .distantFuture)
        // nil live set (launch, before the first list) must NOT erase marks — only expiry sweeps run.
        try store.reconcile(livePublicationIDs: nil, now: Date())
        XCTAssertEqual(store.favourite(id), true, "a launch reconcile with an unknown live set keeps every mark")
    }

    // MARK: The property Carl tests on device — a VIDEO / LIVE love + dwell persists across a store reopen

    func test_videoOrLive_loveAndDwell_persistsAcrossReopen() throws {
        // A video / Live Photo is NEVER display-cached, so under the old design it could get no record and its
        // love + dwell were lost. Here the §8.22 store mints on demand and the marks survive a full reopen.
        let id = UUID()
        do {
            let store = try makeStore()
            try store.setFavourite(id, true, rootExpiresAt: .distantFuture)
            try store.addViewTime(id, delta: 9)
        }
        let reopened = try makeStore()
        XCTAssertEqual(reopened.favourite(id), true, "the video's love survives a store reopen")
        XCTAssertEqual(reopened.viewTime(id), 9, accuracy: 1e-9, "the video's dwell survives a store reopen")
    }
}
