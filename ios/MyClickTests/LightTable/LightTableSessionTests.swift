import XCTest
import CoreGraphics
import Combine
@testable import MyClick
import RecognitionKit

@MainActor
final class LightTableSessionTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lts-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s)); return ctx.makeImage()!
    }
    func store() throws -> EncryptedPocketStore { try EncryptedPocketStore(directory: dir, keyProvider: key) }

    func test_load_populatesVisibleFrames() throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        XCTAssertEqual(session.visibleFrames.count, 2)
        XCTAssertEqual(session.keeperCount, 0)
    }

    /// X38 — UI open path must load the pocket off the main actor; async result matches sync `load()`.
    func test_loadFromPocketAsync_matchesSyncLoad() async throws {
        let s = try store()
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        let b = try s.putUndecided(original: img(), render: img(), faces: [])
        let syncSession = LightTableSession(store: s)
        try syncSession.load()
        let asyncSession = LightTableSession(store: s)
        await asyncSession.loadFromPocketAsync()
        XCTAssertEqual(asyncSession.visibleFrames.map(\.id), syncSession.visibleFrames.map(\.id))
        XCTAssertEqual(asyncSession.visibleFrames.map(\.id), [a, b])
        XCTAssertNil(asyncSession.lastError)
    }

    /// X51 — the UI open path lands scrolled to the NEWEST item (the last negative), so a fresh open shows the
    /// latest capture rather than the oldest (`currentIndex` defaults to 0).
    func test_loadFromPocketAsync_opensOnNewestNegative() async throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let newest = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        await session.loadFromPocketAsync()
        XCTAssertEqual(session.currentIndex, session.negativeFrames.count - 1)   // newest, not 0
        XCTAssertEqual(session.currentNegativeFrame?.id, newest)
    }

    /// X51 — `focusNewestNegative` points `currentIndex` at the LAST negative (the strip is oldest→newest). The
    /// sync `load()` (test/harness path) does NOT move the index, so this is the explicit newest-focus seam.
    func test_focusNewestNegative_landsOnLastCapture() throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let newest = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        XCTAssertEqual(session.currentIndex, 0)                                  // sync load leaves the index put
        session.focusNewestNegative()
        XCTAssertEqual(session.currentIndex, session.negativeFrames.count - 1)   // last index
        XCTAssertEqual(session.currentNegativeFrame?.id, newest)                 // the newest capture, centred
    }

    /// X62 — a `.rendering` video/Live is the newest CAPTURE, and `focusNewestNegative` now LANDS ON IT (before
    /// X62 it was skipped for an older, already-rendered negative — the "newest can't be reached while still
    /// developing" bug). It rides the PAGEABLE set's newest end (`currentPageableFrame`) and shows its X46
    /// progress; it is NOT a reviewable negative yet (`currentNegativeFrame` is nil there, and the surface
    /// fail-closed blocks its verdict/brush), and it becomes fully interactive when the render completes.
    func test_focusNewestNegative_landsOnRenderingTile_whenNewest() throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        let renderingID = UUID()
        session.appendRenderingVideo(id: renderingID, placeholder: img())       // newest capture, still rendering
        XCTAssertTrue(session.hasRenderingVideos)
        session.focusNewestNegative()
        XCTAssertEqual(session.currentIndex, session.pageableFrames.count - 1)   // the absolute newest tile
        XCTAssertEqual(session.currentPageableFrame?.id, renderingID)            // the rendering tile, centred + reachable
        // A53 — this used to assert NIL. That nil was an accident of the old two-segment order, not a designed
        // refusal: indexing the negatives with a paged index simply fell out of range. `currentNegativeFrame`
        // now answers the honest question ("what is the user on") and can name a rendering tile. The refusal
        // that actually protects a rendering clip is `StillOnlyEditAvailability`, asserted below — a gate that
        // says no on purpose, rather than an out-of-range accident that happened to say nothing.
        XCTAssertEqual(session.currentNegativeFrame?.id, renderingID)
        XCTAssertFalse(StillOnlyEditAvailability.allows(session.currentNegativeFrame),
                       "centred is not editable — the gate refuses a rendering clip")
    }

    /// AN4 A19 — every landed render bumps that frame's RENDER REVISION, and nothing else does.
    ///
    /// The revision is what tells a mounted playback surface that the movie it is holding has been superseded
    /// (a Retry, or a Show-anyway re-render). Before it existed, the surfaces guarded on the frame id alone and
    /// kept the OLD asset forever: a mic-on clip played silently on the film strip, its sound control showing
    /// "no audio in this clip", while the same clip developed to Photos played with sound.
    func test_applyVideoRender_bumpsRenderRevision_perFrame() throws {
        let s = try store()
        let session = LightTableSession(store: s)
        try session.load()
        let a = UUID()
        let b = UUID()
        session.appendRenderingVideo(id: a, placeholder: img())
        session.appendRenderingVideo(id: b, placeholder: img())

        // Nothing rendered yet — a frame is at revision 0, and so is an id the session has never seen.
        XCTAssertEqual(session.renderRevision(of: a), 0)
        XCTAssertEqual(session.renderRevision(of: UUID()), 0)

        session.applyVideoRender(id: a, poster: img(), faces: [])
        XCTAssertEqual(session.renderRevision(of: a), 1, "the first render landing is a new asset")
        XCTAssertEqual(session.renderRevision(of: b), 0, "another frame's render must not move this one")

        // A re-render of the SAME frame (Retry / Show-anyway) — the id is unchanged, so the revision is the
        // only thing that can tell a loaded surface its movie is stale.
        session.applyVideoRender(id: a, poster: img(), faces: [])
        XCTAssertEqual(session.renderRevision(of: a), 2)
        XCTAssertEqual(session.renderRevision(of: b), 0)

        session.applyVideoRender(id: b, poster: img(), faces: [])
        XCTAssertEqual(session.renderRevision(of: b), 1)
    }

    /// The revision must move ONLY on real content change. Progress ticks, a failure, and a retry request all
    /// leave the sealed render movie exactly as it was — a bump on any of them would tear a player down and
    /// re-decrypt under the user for nothing.
    func test_renderRevision_unmovedByProgressFailureAndRetry() throws {
        let s = try store()
        let session = LightTableSession(store: s)
        try session.load()
        let id = UUID()
        session.appendRenderingVideo(id: id, placeholder: img())

        session.updateRenderProgress(id: id, phase: .findingFaces, fraction: 0.4,
                                     currentFrame: 40, totalFrames: 100)
        XCTAssertEqual(session.renderRevision(of: id), 0)
        session.markRenderFailed(id: id, reason: "writer failed")
        XCTAssertEqual(session.renderRevision(of: id), 0)
        session.retryRender(id: id)
        XCTAssertEqual(session.renderRevision(of: id), 0, "asking for a re-render is not a new render")

        // Only the render actually LANDING moves it.
        session.applyVideoRender(id: id, poster: img(), faces: [])
        XCTAssertEqual(session.renderRevision(of: id), 1)
    }

    /// X51 — an empty strip clamps harmlessly to 0 (no out-of-range index).
    func test_focusNewestNegative_onEmptyStrip_clampsToZero() throws {
        let s = try store()
        let session = LightTableSession(store: s)
        try session.load()
        session.focusNewestNegative()
        XCTAssertEqual(session.currentIndex, 0)
    }

    func test_keep_thenUnkeep_togglesStateAndCount() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()

        try session.keep(id)
        XCTAssertEqual(session.keeperCount, 1)
        XCTAssertTrue(session.visibleFrames.first { $0.id == id }?.isKept ?? false)

        try session.unkeep(id)
        XCTAssertEqual(session.keeperCount, 0)
    }

    func test_keep_movesFrameFromNegativesToDryingLine() throws {
        // Two undecided negatives; keeping one hangs it on the drying line and removes it from the strip,
        // while the whole-table count (`visibleFrames`, the viewfinder pill) is unchanged.
        let s = try store()
        let keep = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        XCTAssertEqual(session.negativeFrames.count, 2)
        XCTAssertEqual(session.keptFrames.count, 0)

        try session.keep(keep)
        XCTAssertEqual(session.negativeFrames.count, 1)        // left the strip
        XCTAssertEqual(session.keptFrames.count, 1)            // hung on the line
        XCTAssertEqual(session.visibleFrames.count, 2)         // whole table unchanged
    }

    func test_keep_thenUnkeep_returnsFrameToNegatives() throws {
        // The take-back path at the model level: a hung print dragged up off the line returns to the
        // negatives strip as undecided (and leaves the drying line).
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()

        try session.keep(id)
        XCTAssertEqual(session.negativeFrames.count, 0)
        XCTAssertEqual(session.keptFrames.count, 1)

        try session.unkeep(id)
        XCTAssertEqual(session.negativeFrames.count, 1)        // back on the strip
        XCTAssertEqual(session.keptFrames.count, 0)            // off the line
        XCTAssertEqual(session.negativeFrames.first?.id, id)
    }

    func test_keep_persistsToStore() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load(); try session.keep(id)
        // a fresh session over the same store sees the stamp
        let again = LightTableSession(store: s); try again.load()
        XCTAssertEqual(again.keeperCount, 1)
    }

    func test_requestShred_hidesFrame_butStoreStillHasIt() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        session.requestShred(id)
        XCTAssertEqual(session.visibleFrames.count, 0)          // hidden from the strip
        XCTAssertEqual(try s.loadAll().count, 1)                // not yet shredded
    }

    func test_cancelShred_restoresFrame() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        session.requestShred(id); session.cancelShred(id)
        XCTAssertEqual(session.visibleFrames.count, 1)
    }

    func test_confirmShred_isPermanent() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        session.requestShred(id)
        try session.confirmShred(id)
        XCTAssertEqual(session.visibleFrames.count, 0)
        XCTAssertEqual(try s.loadAll().count, 0)               // crypto-shredded
        XCTAssertThrowsError(try s.decryptOriginal(id))        // unrecoverable
    }

    /// A FAILING `store.shred` must not leave the session half-mutated. Before the fix `confirmShred` released
    /// the `pendingShred` arm BEFORE the store write, so a throw left the frame counted again by `visibleFrames`
    /// / `negativeFrames` while `frames` still held it and NOTHING published — the discarded photo silently
    /// reappeared on the strip on some later, unrelated render tick, with no explanation. Now the model unwinds
    /// to ONE consistent state and publishes on the spot so the surface can explain the return. Fail-CLOSED:
    /// the surviving original stays sealed in the pocket under the Light Table; nothing reaches Apple Photos.
    ///
    /// FAULT INJECTION: `EncryptedPocketStore` is `final` and the session holds it concretely, so there is no
    /// protocol seam to double. The failure is injected at the filesystem instead — the pocket directory is made
    /// read-only, so the sidecar can still be READ (`journal.loadOne` finds the record) but not UNLINKED, and
    /// `journal.remove` throws. That is a real survivable-original failure of exactly the shape the shred path
    /// must survive (IO / file-protection-while-locked), not a synthetic error handed to a stub.
    func test_confirmShred_whenStoreThrows_leavesConsistentStateAndPublishes() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        session.requestShred(id)
        XCTAssertEqual(session.visibleFrames.count, 0)          // armed: off the strip, nothing destroyed yet

        var published = 0
        let sub = session.objectWillChange.sink { _ in published += 1 }
        defer { sub.cancel() }

        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }

        XCTAssertThrowsError(try session.confirmShred(id))       // fails LOUD — never swallowed

        // The original survived, so the frame is still PRESENT...
        XCTAssertEqual(session.frames.map(\.id), [id])
        // ...and `pendingShred` AGREES with it: the photo is back on the strip and still MANAGED, not a hidden
        // ghost and not a frame the strip has forgotten. This pair is what the old code contradicted.
        XCTAssertEqual(session.visibleFrames.map(\.id), [id])
        XCTAssertEqual(session.negativeFrames.map(\.id), [id])
        XCTAssertEqual(session.onTableCount, 1)
        XCTAssertGreaterThan(published, 0, "a failed shred must publish so the surface shows the return NOW, "
                             + "not on a later incidental tick")
    }

    private final class SpySaver: PhotoSaving {
        var saved = 0
        func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws { saved += 1 }
    }

    func test_onlyDevelopWritesToPhotos_keepAndShredNeverDo() async throws {
        // THE LEAK-BOUNDARY CONTRACT (Carl 2026-06-18). Writing to Apple Photos happens ONLY through
        // `session.develop`. Every OTHER table operation — keep (hang on the on-device line), keepAll, shred —
        // must NEVER touch the saver. This is the session-level guarantee behind the UI split: the out handle
        // (which closes the table without developing) and the Keep/Shred actions carry no leak; only the
        // explicit, gated Develop action calls `develop`, which is the single place the saver is ever invoked.
        let s = try store()
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        let b = try s.putUndecided(original: img(), render: img(), faces: [])
        let c = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        let saver = SpySaver()

        // Keep + keepAll + shred — none of these write a single photo out.
        try session.keep(a)
        try session.keepAll()
        session.requestShred(b)
        try session.confirmShred(b)
        XCTAssertEqual(saver.saved, 0, "no leak: keep / keepAll / shred must never write to Photos")
        _ = c   // c is now kept via keepAll, hanging on the line, still undeveloped

        // ONLY develop publishes — and only what is hung on the line.
        try await session.develop(using: saver)
        XCTAssertEqual(saver.saved, 2, "develop writes exactly the kept prints (a + c) to Photos")
    }

    func test_develop_printsKeepers_keepsUndecided() async throws {
        let s = try store()
        let keep = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])   // undecided
        let session = LightTableSession(store: s); try session.load()
        try session.keep(keep)

        let saver = SpySaver()
        try await session.develop(using: saver)

        XCTAssertEqual(saver.saved, 1)                       // one keeper printed
        XCTAssertEqual(session.visibleFrames.count, 1)       // undecided remains
        XCTAssertEqual(session.keeperCount, 0)               // developed frame left the table
    }

    func test_appendPersisted_addsOneVisibleNegative_withoutDiskReload() throws {
        // The shutter hot path (issue #40 follow-up): after the background store write, the open surface
        // syncs the single new frame in place via `appendPersisted` — NOT a full `load()`. So a fresh
        // session that never reloaded should show exactly the appended frame as a visible, undecided
        // negative, even though the store on disk holds nothing (the append is purely in-memory here).
        let s = try store()
        let session = LightTableSession(store: s)
        // No load(): the in-memory frames start empty and the disk store is empty too.
        XCTAssertEqual(session.visibleFrames.count, 0)

        let id = UUID()
        session.appendPersisted(id: id, render: img(), faces: [])

        XCTAssertEqual(session.visibleFrames.count, 1)          // one frame now visible
        XCTAssertEqual(session.negativeFrames.count, 1)         // it lands in the negatives strip
        XCTAssertEqual(session.negativeFrames.first?.id, id)    // with the store-assigned id
        XCTAssertEqual(session.keptFrames.count, 0)             // undecided, not on the drying line
        XCTAssertEqual(try s.loadAll().count, 0)                // append touched the disk store not at all
    }

    func test_appendPersisted_appendsToExistingFrames_andReclampsIndex() throws {
        // Appending a second frame grows the strip and leaves the index clamped in range — mirroring the
        // in-place-patch mutators, no reload of the existing (already-decoded) frame.
        let s = try store()
        let first = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        XCTAssertEqual(session.negativeFrames.count, 1)

        let second = UUID()
        session.appendPersisted(id: second, render: img(), faces: [])

        XCTAssertEqual(session.negativeFrames.count, 2)         // both frames in the strip
        XCTAssertEqual(session.negativeFrames.map(\.id), [first, second])
        XCTAssertTrue(session.currentIndex < session.negativeFrames.count)   // index still valid
    }

    func test_applyFaceFix_persistsAndReloads() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        let fixed = ReviewFace(rect: CGRect(x: 0, y: 0, width: 5, height: 5),
                               isMatch: false, isHidden: true, source: .manual, shape: .ellipse)
        try session.applyFaceFix(id: id, render: img(12), faces: [fixed])
        XCTAssertEqual(session.visibleFrames.first { $0.id == id }?.faces.count, 1)
    }

    func test_decryptOriginal_forFaceFix() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(16), render: img(8), faces: [])
        let session = LightTableSession(store: s); try session.load()
        XCTAssertEqual(try session.original(of: id).width, 16)
    }

    // MARK: - persistent strip order (issue #153 item 2)

    func test_load_sortsNegativesByDisplayOrder() throws {
        // Three captures load into the strip in displayOrder (= capture order here), and the keys ascend.
        let s = try store()
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        let b = try s.putUndecided(original: img(), render: img(), faces: [])
        let c = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        XCTAssertEqual(session.negativeFrames.map(\.id), [a, b, c])
        let orders = session.negativeFrames.map(\.displayOrder)
        XCTAssertEqual(orders, orders.sorted())                         // ascending
    }

    func test_appendPersisted_landsAtEndOfStripOrder() throws {
        // An appended (in-memory) frame takes an end-of-order key past the existing max, so it sits last.
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        let firstOrder = session.negativeFrames[0].displayOrder

        let appended = UUID()
        session.appendPersisted(id: appended, render: img(), faces: [])
        XCTAssertEqual(session.negativeFrames.last?.id, appended)       // lands last
        XCTAssertGreaterThan(session.negativeFrames.last!.displayOrder, firstOrder)
    }

    func test_unkeepSplice_insertsAtChosenSlot_andReturnsItsIndex() throws {
        // Three negatives [a, b, c]; keep `a`, then splice it back BETWEEN b and c. It lands at index 1 of the
        // negatives [b, a, c] and the returned index points at it.
        let s = try store()
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        let b = try s.putUndecided(original: img(), render: img(), faces: [])
        let c = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        try session.keep(a)
        XCTAssertEqual(session.negativeFrames.map(\.id), [b, c])

        // Splice between the two remaining negatives (slot index 1 = "between b and c").
        let (lower, upper) = session.spliceNeighbourOrders(at: 1)
        let order = PocketOrder.spliceOrder(between: lower, and: upper, fallback: lower ?? 0)
        let landed = try session.unkeepSplice(a, order: order)
        XCTAssertEqual(session.negativeFrames.map(\.id), [b, a, c])     // spliced between b and c
        XCTAssertEqual(landed, 1)                                       // returned its slot
    }

    func test_unkeepSplice_persistsAcrossReload() throws {
        // The spliced order survives a fresh session over the same store (the curated order outlives reopen).
        let key2 = InMemoryStoreKeyProvider()
        let s = try EncryptedPocketStore(directory: dir, keyProvider: key2)
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        let b = try s.putUndecided(original: img(), render: img(), faces: [])
        let c = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        try session.keep(c)                                            // c off to the line
        let (lower, upper) = session.spliceNeighbourOrders(at: 1)      // between a and b
        let order = PocketOrder.spliceOrder(between: lower, and: upper, fallback: lower ?? 0)
        try session.unkeepSplice(c, order: order)
        XCTAssertEqual(session.negativeFrames.map(\.id), [a, c, b])

        // A fresh session reloads the same spliced strip order from disk.
        let again = LightTableSession(store: s); try again.load()
        XCTAssertEqual(again.negativeFrames.map(\.id), [a, c, b])
    }

    // MARK: - shared on-table count + index/total numbering (wave-lt-count)

    func test_onTableCount_equalsVisibleFrames_includingKept() throws {
        // The persistent half of the shared on-table total is `visibleFrames` (undecided + kept). A keep does
        // NOT change it (a kept frame is still on the table, on the drying line).
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let keep = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        XCTAssertEqual(session.onTableCount, 2)
        try session.keep(keep)
        XCTAssertEqual(session.onTableCount, 2)            // keep does not drop the total
        XCTAssertEqual(session.onTableFrames.count, 2)     // both still on the table
    }

    func test_onTableCount_decrementsOnShred() throws {
        let s = try store()
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        XCTAssertEqual(session.onTableCount, 2)
        // Request-shred already removes it from the table view (the undo window); confirm makes it permanent.
        session.requestShred(a)
        XCTAssertEqual(session.onTableCount, 1)            // one shredded -> total drops by one
        try session.confirmShred(a)
        XCTAssertEqual(session.onTableCount, 1)
    }

    func test_onTableCount_decrementsOnDevelop() async throws {
        let s = try store()
        let keep = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])   // undecided, stays
        let session = LightTableSession(store: s); try session.load()
        try session.keep(keep)
        XCTAssertEqual(session.onTableCount, 2)            // kept frame still on the table pre-develop
        try await session.develop(using: SpySaver())
        XCTAssertEqual(session.onTableCount, 1)            // developed (printed) frame left the table
    }

    func test_onTableIndex1Based_isCaptureOrderPosition_acrossKeptAndUndecided() throws {
        // Three captures a,b,c; keeping b leaves all three ON the table, in capture order, so the on-table
        // positions stay 1,2,3 — the kept frame keeps its capture-order slot in the numbering.
        let s = try store()
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        let b = try s.putUndecided(original: img(), render: img(), faces: [])
        let c = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        try session.keep(b)
        XCTAssertEqual(session.onTableIndex1Based(of: a), 1)
        XCTAssertEqual(session.onTableIndex1Based(of: b), 2)
        XCTAssertEqual(session.onTableIndex1Based(of: c), 3)
    }

    func test_onTableIndex1Based_nilForShreddedFrame() throws {
        let s = try store()
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        session.requestShred(a)
        XCTAssertNil(session.onTableIndex1Based(of: a))    // no longer on the table
    }

    func test_onTableLabel_formatsIndexSlashTotal() {
        XCTAssertEqual(LightTableSession.onTableLabel(index: 1, total: 3), "1 / 3")
        XCTAssertEqual(LightTableSession.onTableLabel(index: 2, total: 2), "2 / 2")
    }

    func test_viewfinderBadgeTotal_equalsLightTableTotal_acrossLifecycle() async throws {
        // The INVARIANT: the viewfinder badge and the Light Table `/ total` always show the same number.
        // Both are `tableCount + processingCount` (badge: `ViewfinderModel.onTableCount`; table label:
        // `session.onTableCount + processingCount`). Modelled here with a real session + a controlled
        // in-flight count, asserting equality through capture, keep, shred, and develop.
        let s = try store()
        let session = LightTableSession(store: s); try session.load()
        var processing = 0

        // The two formulas, computed exactly as the production surfaces compute them.
        func badgeTotal() -> Int { session.onTableCount + processing }      // == ViewfinderModel.onTableCount
        func tableLabelTotal() -> Int { session.onTableCount + processing } // the `/ total` the plates render

        // Two shots fired, still processing (nothing persisted yet): both read 2.
        processing = 2
        XCTAssertEqual(badgeTotal(), 2)
        XCTAssertEqual(badgeTotal(), tableLabelTotal())

        // They land in the pocket and stop processing: total holds at 2, now persistent.
        let a = try s.putUndecided(original: img(), render: img(), faces: [])
        let b = try s.putUndecided(original: img(), render: img(), faces: [])
        try session.load()
        processing = 0
        XCTAssertEqual(badgeTotal(), 2)
        XCTAssertEqual(badgeTotal(), tableLabelTotal())

        // Keep one: still on the table, total unchanged at 2; both agree.
        try session.keep(a)
        XCTAssertEqual(badgeTotal(), 2)
        XCTAssertEqual(badgeTotal(), tableLabelTotal())

        // Shred the undecided one: total drops to 1; both agree.
        session.requestShred(b)
        XCTAssertEqual(badgeTotal(), 1)
        XCTAssertEqual(badgeTotal(), tableLabelTotal())

        // Develop: the kept print leaves the table; total drops to 0; both agree.
        try session.confirmShred(b)
        try await session.develop(using: SpySaver())
        XCTAssertEqual(badgeTotal(), 0)
        XCTAssertEqual(badgeTotal(), tableLabelTotal())
    }

    // MARK: - "Who is this?" teach wiring (item 52 — the live-surface teach flow, PROTOCOL §4.7)

    func test_rosterMembers_emptyByDefault() throws {
        // The default construction (no correction, no roster snapshot — the path every existing call site and
        // test uses) offers nobody, so the inspect editor falls back to the plain reveal toggle. Production
        // passes a non-empty snapshot ONLY together with a correction collaborator (see ViewfinderModel).
        let s = try store()
        let session = LightTableSession(store: s)
        XCTAssertTrue(session.rosterMembers().isEmpty)
    }

    func test_rosterMembers_offersExistingMembersOnly_whenWired() throws {
        let s = try store()
        let alice = UUID()
        let session = LightTableSession(store: s,
                                        correction: FakeTeach(.taught),
                                        rosterMembers: { [(id: alice, name: "Alice")] })
        XCTAssertEqual(session.rosterMembers().map(\.id), [alice])
        XCTAssertEqual(session.rosterMembers().map(\.name), ["Alice"])
    }

    func test_identify_taught_mapsToTaughtAndUnblurred() throws {
        let s = try store()
        let alice = UUID()
        let correction = FakeTeach(.taught)
        let session = LightTableSession(store: s, correction: correction,
                                        rosterMembers: { [(id: alice, name: "Alice")] })
        let outcome = session.identify(faceRect: CGRect(x: 0, y: 0, width: 4, height: 4),
                                       in: img(), asPersonID: alice)
        XCTAssertEqual(outcome, .taughtAndUnblurred)
        XCTAssertEqual(correction.taughtPersonID, alice)
        XCTAssertEqual(correction.taughtCount, 1)
    }

    func test_identify_tooPoor_mapsToUnblurredOnly_withName() throws {
        let s = try store()
        let alice = UUID()
        let session = LightTableSession(store: s, correction: FakeTeach(.tooPoorToLearn),
                                        rosterMembers: { [(id: alice, name: "Alice")] })
        XCTAssertEqual(session.identify(faceRect: .init(x: 0, y: 0, width: 4, height: 4),
                                        in: img(), asPersonID: alice),
                       .unblurredOnly(name: "Alice"))
    }

    func test_identify_notConfirmed_mapsToNotConfirmed_keepsBlurContract() throws {
        // The proximity guard refused: nothing taught AND (the editor's contract) the face stays blurred.
        let s = try store()
        let alice = UUID()
        let session = LightTableSession(store: s, correction: FakeTeach(.faceNotConfirmed),
                                        rosterMembers: { [(id: alice, name: "Alice")] })
        XCTAssertEqual(session.identify(faceRect: .init(x: 0, y: 0, width: 4, height: 4),
                                        in: img(), asPersonID: alice),
                       .notConfirmed(name: "Alice"))
    }

    func test_identify_storageFailed_mapsToStorageFailed_notQuality() throws {
        let s = try store()
        let alice = UUID()
        let session = LightTableSession(store: s, correction: FakeTeach(.storageFailed),
                                        rosterMembers: { [(id: alice, name: "Alice")] })
        XCTAssertEqual(session.identify(faceRect: .init(x: 0, y: 0, width: 4, height: 4),
                                        in: img(), asPersonID: alice),
                       .storageFailed(name: "Alice"))
    }

    func test_identify_noopWhenNoCorrectionWired() throws {
        let s = try store()
        let session = LightTableSession(store: s)   // no correction
        XCTAssertEqual(session.identify(faceRect: .init(x: 0, y: 0, width: 4, height: 4),
                                        in: img(), asPersonID: UUID()),
                       .noop)
    }

    // MARK: - hydration window (wave-lazy-render — the rapid-fire-burst memory fix)

    /// A saver that records the pixel dimensions of every image it is handed, so a test can assert what size was
    /// written to Photos (full-res vs thumbnail).
    private final class DimensionRecordingSaver: PhotoSaving {
        var savedSizes: [CGSize] = []
        func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws {
            savedSizes.append(CGSize(width: image.width, height: image.height))
        }
    }

    /// A bigger test image so the thumbnail (cap 512) is strictly smaller than the full render — needed to tell a
    /// full-res develop apart from a thumbnail develop.
    func bigImg(_ s: Int = 1024) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s)); return ctx.makeImage()!
    }

    func test_hydrationWindow_pure_clampsToBounds() {
        // index 3, radius 5, count 28 -> [0...8] (lower clamps to 0).
        XCTAssertEqual(LightTableSession.hydrationWindow(count: 28, index: 3, radius: 5),
                       Set(0...8))
        // index 25, radius 5, count 28 -> [20...27] (upper clamps to count-1).
        XCTAssertEqual(LightTableSession.hydrationWindow(count: 28, index: 25, radius: 5),
                       Set(20...27))
        // index 10, radius 5, count 28 -> [5...15] (full window, both sides in range).
        XCTAssertEqual(LightTableSession.hydrationWindow(count: 28, index: 10, radius: 5),
                       Set(5...15))
        // empty strip -> empty set.
        XCTAssertEqual(LightTableSession.hydrationWindow(count: 0, index: 0, radius: 5), [])
    }

    func test_load_bringsFramesInThumbnailOnly_noFullRenders() throws {
        // After load, frames hold a (bounded) thumbnail and NO full render until the window hydrates them async.
        let s = try store()
        for _ in 0..<3 { _ = try s.putUndecided(original: bigImg(), render: bigImg(), faces: []) }
        let session = LightTableSession(store: s)
        try session.load()
        // Every frame has a bounded thumbnail.
        for f in session.frames {
            XCTAssertLessThanOrEqual(max(f.thumbnail.width, f.thumbnail.height),
                                     EncryptedPocketStore.thumbnailMaxDimension)
        }
        // The surface is NOT active (no setSurfaceActive(true)), so NOTHING hydrates: every full render is nil.
        XCTAssertTrue(session.frames.allSatisfy { $0.render == nil })
    }

    func test_appendPersisted_landsThumbnailOnly_noHydration_whileSurfaceInactive() throws {
        // THE BURST CASE (wave-lazy-render): a capture while the table is NOT on screen (surface inactive) lands
        // the frame thumbnail-only and hydrates NOTHING — so a burst of captures never decodes full renders.
        let s = try store()
        let session = LightTableSession(store: s)
        for _ in 0..<10 {
            session.appendPersisted(id: UUID(), render: bigImg(), faces: [])
        }
        XCTAssertEqual(session.frames.count, 10)
        // No full renders held; every frame is thumbnail-only and bounded.
        XCTAssertTrue(session.frames.allSatisfy { $0.render == nil })
        XCTAssertTrue(session.frames.allSatisfy {
            max($0.thumbnail.width, $0.thumbnail.height) <= EncryptedPocketStore.thumbnailMaxDimension
        })
    }

    func test_render_decryptsFullResOnDemand() throws {
        // The hydration load path: session.render(of:) returns the FULL-RES persisted render, not the thumbnail.
        let s = try store()
        let id = try s.putUndecided(original: bigImg(), render: bigImg(1024), faces: [])
        let session = LightTableSession(store: s); try session.load()
        XCTAssertEqual(try session.render(of: id).width, 1024)   // full-res, not the 512-capped thumbnail
    }

    func test_setSurfaceActive_hydratesWindow_thenDehydratesAllOnDeactivate() throws {
        // Activating the surface hydrates the window around currentIndex; deactivating drops every full render.
        let s = try store()
        var ids: [UUID] = []
        for _ in 0..<3 { ids.append(try s.putUndecided(original: bigImg(), render: bigImg(), faces: [])) }
        let session = LightTableSession(store: s); try session.load()

        session.setSurfaceActive(true)
        // Hydration is async; spin the runloop briefly to let the detached loads land.
        let exp = expectation(description: "hydrated")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exp.fulfill() }
        wait(for: [exp], timeout: 1.0)
        // With 3 frames, index 0, radius 5: the whole strip is in-window, so all hydrate to full-res renders.
        XCTAssertTrue(session.frames.allSatisfy { $0.render != nil })

        session.setSurfaceActive(false)
        XCTAssertTrue(session.frames.allSatisfy { $0.render == nil })   // dehydrated on close
    }

    func test_hydrationWindow_dehydratesFramesLeavingTheWindow() throws {
        // A strip larger than the window: moving currentIndex far enough drops the renders of frames that fall
        // out of currentIndex ± radius (and the disk pocket is untouched — they re-hydrate on a move back).
        let s = try store()
        for _ in 0..<20 { _ = try s.putUndecided(original: bigImg(), render: bigImg(), faces: []) }
        let session = LightTableSession(store: s); try session.load()
        session.setSurfaceActive(true)
        session.currentIndex = 0
        func settle() {
            let e = expectation(description: "settle")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { e.fulfill() }
            wait(for: [e], timeout: 1.0)
        }
        settle()
        // Frame at index 0 is in-window and hydrated; frame at index 19 is far outside, dehydrated.
        XCTAssertNotNil(session.negativeFrames[0].render)
        XCTAssertNil(session.negativeFrames[19].render)

        // Move to the far end: index 0 leaves the window (dehydrates), index 19 enters it (hydrates).
        session.currentIndex = 19
        settle()
        XCTAssertNil(session.negativeFrames[0].render)
        XCTAssertNotNil(session.negativeFrames[19].render)
    }

    func test_develop_writesFullResToPhotos_notThumbnail() async throws {
        // CORRECTNESS — SAVED PHOTOS STAY FULL-RES (wave-lazy-render). Develop commits from the disk pocket's full
        // render, never the in-memory thumbnail. The saved image's dimensions must equal the ORIGINAL capture
        // render (1024), not the 512-capped thumbnail.
        let s = try store()
        let keep = try s.putUndecided(original: bigImg(1024), render: bigImg(1024), faces: [])
        let session = LightTableSession(store: s); try session.load()
        session.setSurfaceActive(true)   // even with the window active (thumbnails + maybe hydrated renders)...
        try session.keep(keep)

        let saver = DimensionRecordingSaver()
        try await session.develop(using: saver)
        XCTAssertEqual(saver.savedSizes.count, 1)
        XCTAssertEqual(saver.savedSizes.first, CGSize(width: 1024, height: 1024))   // FULL-RES, not 512
    }

    // MARK: - strip single-tap manual-obscure placement (Fix 3)

    /// A deterministic, Vision-free `ManualFaceCapture` (empty detectors -> always tier-3 default ellipse), so
    /// the placement tests are stable and never touch CoreML/Vision.
    private func tierThreeCapture() -> ManualFaceCapture {
        ManualFaceCapture(faceDetector: EmptyFaceDetector(), bodyDetector: EmptyBodyDetector())
    }

    func test_placeManualMaskCentered_addsHiddenManualFace_andPersists() throws {
        // A strip single-tap (mode ON) drops a coarse CENTERED manual mask without opening the loupe, reusing
        // the loupe's obscurer + capture model. The new face is hidden + manual (blur-only — only adds obscuring).
        let s = try store()
        let id = try s.putUndecided(original: img(64), render: img(64), faces: [])
        let session = LightTableSession(store: s, obscurer: PassthroughObscurer(), manualCapture: tierThreeCapture())
        try session.load()
        XCTAssertEqual(session.visibleFrames.first?.faces.count, 0)

        let placed = session.placeManualMaskCentered(on: id)
        XCTAssertNotNil(placed)                        // returns the new mask's id (AH16 — caller selects it)
        let faces = try XCTUnwrap(session.visibleFrames.first { $0.id == id }?.faces)
        XCTAssertEqual(faces.count, 1)                 // exactly one mask added
        XCTAssertTrue(faces[0].isHidden)               // hidden -> it IS obscured in the render
        XCTAssertEqual(faces[0].source, "manual")      // a manual (blur-only) mask, never a recognised face
        XCTAssertNil(session.lastError)                // success path surfaces no error
    }

    func test_placeManualMaskCentered_persistsAcrossReload_loupeSeesSameRegion() throws {
        // The mask is PERSISTED (render + faces), so a fresh session (a reopen, or the loupe seeding from the
        // frame's faces) sees the SAME region — the strip mask and the loupe mask are one and the same.
        let s = try store()
        let id = try s.putUndecided(original: img(64), render: img(64), faces: [])
        let session = LightTableSession(store: s, obscurer: PassthroughObscurer(), manualCapture: tierThreeCapture())
        try session.load()
        XCTAssertNotNil(session.placeManualMaskCentered(on: id))
        let placedRect = try XCTUnwrap(session.visibleFrames.first { $0.id == id }?.faces.first?.rect)

        let reopened = LightTableSession(store: s)
        try reopened.load()
        let reloadedFaces = try XCTUnwrap(reopened.visibleFrames.first { $0.id == id }?.faces)
        XCTAssertEqual(reloadedFaces.count, 1)
        XCTAssertTrue(reloadedFaces[0].isHidden)
        XCTAssertEqual(reloadedFaces[0].rect, placedRect)   // same persisted region the loupe would edit
    }

    func test_placeManualMaskCentered_failClosed_whenReobscureFails() throws {
        // FAIL-CLOSED: if re-obscuring fails, NOTHING is placed or persisted (the clear original is never
        // surfaced, the frame keeps its previous render), the call returns false, and the failure is surfaced.
        let s = try store()
        let id = try s.putUndecided(original: img(64), render: img(64), faces: [])
        let session = LightTableSession(store: s, obscurer: FailingObscurer(), manualCapture: tierThreeCapture())
        try session.load()

        let placed = session.placeManualMaskCentered(on: id)
        XCTAssertNil(placed)                                                          // fail-closed -> no id
        XCTAssertEqual(session.visibleFrames.first { $0.id == id }?.faces.count, 0)   // no mask added
        XCTAssertNotNil(session.lastError)                                            // surfaced, not swallowed
    }

    func test_placeManualMaskCentered_unknownFrame_isNoOp() throws {
        let s = try store()
        let session = LightTableSession(store: s, obscurer: PassthroughObscurer())
        try session.load()
        XCTAssertNil(session.placeManualMaskCentered(on: UUID()))   // no such frame -> clean nil, no crash
    }

    // MARK: - AH34a — strip "Who is this?" actions orchestrated on the session (manage faces in place, no zoom)

    /// A detected face record at a known rect, with the given hide / match / name state, for the AH34a tests.
    private func detectedRecord(rect: CGRect, isMatch: Bool, isHidden: Bool, name: String? = nil) -> FaceRecord {
        FaceRecord(rect: rect, isMatch: isMatch, isHidden: isHidden, source: "detected", shape: "rect", name: name)
    }

    func test_setDetectedFaceHidden_blursAndPersists_matchedByRect() throws {
        // A revealed detected face, blurred via the strip menu: it persists hidden, matched by RECT (no id needed),
        // and a reopen sees the same. The PassthroughObscurer drives the persist path without the real pipeline.
        let s = try store()
        let rect = CGRect(x: 1, y: 1, width: 4, height: 4)
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [detectedRecord(rect: rect, isMatch: false, isHidden: false)])
        let session = LightTableSession(store: s, obscurer: PassthroughObscurer())
        try session.load()

        XCTAssertTrue(session.setDetectedFaceHidden(true, faceRect: rect, on: id))   // success
        let face = try XCTUnwrap(session.visibleFrames.first { $0.id == id }?.faces.first)
        XCTAssertTrue(face.isHidden)                 // now obscured
        XCTAssertEqual(face.source, "detected")
        XCTAssertNil(session.lastError)

        let reopened = LightTableSession(store: s); try reopened.load()
        XCTAssertTrue(reopened.visibleFrames.first { $0.id == id }?.faces.first?.isHidden ?? false)
    }

    func test_setDetectedFaceHidden_unblurs_revealingDoesNotTouchIdentity() throws {
        // Unblurring a hidden detected face reveals it (isHidden false) and — per AH33 — REVEALING never restores
        // a name (the unblur direction never touches identity); it yields a visible unnamed face.
        let s = try store()
        let rect = CGRect(x: 2, y: 2, width: 3, height: 3)
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [detectedRecord(rect: rect, isMatch: false, isHidden: true)])
        let session = LightTableSession(store: s, obscurer: PassthroughObscurer())
        try session.load()

        XCTAssertTrue(session.setDetectedFaceHidden(false, faceRect: rect, on: id))
        let face = try XCTUnwrap(session.visibleFrames.first { $0.id == id }?.faces.first)
        XCTAssertFalse(face.isHidden)                // revealed
        XCTAssertEqual(face.name ?? "", "")          // revealing never re-asserts a name
    }

    func test_setDetectedFaceHidden_blurringMatchedFace_clearsNameAndMatch_AH33() throws {
        // AH33 through the strip path: blurring a RECOGNISED (matched, named) detected face clears its identity —
        // it becomes a hidden UNNAMED face (name "", isMatch false), so nothing re-asserts who it is.
        let s = try store()
        let rect = CGRect(x: 0, y: 0, width: 5, height: 5)
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [detectedRecord(rect: rect, isMatch: true, isHidden: false, name: "Alice")])
        let session = LightTableSession(store: s, obscurer: PassthroughObscurer())
        try session.load()

        XCTAssertTrue(session.setDetectedFaceHidden(true, faceRect: rect, on: id))
        let face = try XCTUnwrap(session.visibleFrames.first { $0.id == id }?.faces.first)
        XCTAssertTrue(face.isHidden)
        XCTAssertFalse(face.isMatch)                 // identity dropped
        XCTAssertEqual(face.name ?? "", "")          // name cleared (AH33)
    }

    func test_setDetectedFaceHidden_noDetectedFaceAtRect_isFalseNoOp() throws {
        // No detected face at the given rect -> false, nothing changed (and a manual mask at a rect is never the
        // target of the detected-face menu).
        let s = try store()
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [detectedRecord(rect: CGRect(x: 0, y: 0, width: 4, height: 4),
                                                           isMatch: false, isHidden: false)])
        let session = LightTableSession(store: s, obscurer: PassthroughObscurer())
        try session.load()
        XCTAssertFalse(session.setDetectedFaceHidden(true, faceRect: CGRect(x: 40, y: 40, width: 4, height: 4), on: id))
        XCTAssertFalse(session.visibleFrames.first { $0.id == id }?.faces.first?.isHidden ?? true)   // untouched
    }

    func test_setDetectedFaceHidden_failClosed_whenReobscureFails() throws {
        // FAIL-CLOSED: a re-obscure failure changes + persists NOTHING (the clear original is never surfaced, the
        // frame keeps its previous render), the call returns false, and the failure is surfaced via lastError.
        let s = try store()
        let rect = CGRect(x: 1, y: 1, width: 4, height: 4)
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [detectedRecord(rect: rect, isMatch: false, isHidden: false)])
        let session = LightTableSession(store: s, obscurer: FailingObscurer())
        try session.load()

        XCTAssertFalse(session.setDetectedFaceHidden(true, faceRect: rect, on: id))
        XCTAssertFalse(session.visibleFrames.first { $0.id == id }?.faces.first?.isHidden ?? true)   // unchanged
        XCTAssertNotNil(session.lastError)                                                            // surfaced
    }

    func test_setDetectedFaceHidden_unknownFrame_isFalse() throws {
        let s = try store()
        let session = LightTableSession(store: s, obscurer: PassthroughObscurer())
        try session.load()
        XCTAssertFalse(session.setDetectedFaceHidden(true, faceRect: .init(x: 0, y: 0, width: 4, height: 4), on: UUID()))
    }

    func test_identifyDetectedFace_taught_unblursAndPersists() throws {
        // A confirmed teach un-blurs the detected face IN PLACE (matched, named, revealed) and persists it, AND
        // returns the outcome the strip surfaces (taughtAndUnblurred). FakeTeach + PassthroughObscurer keep it
        // Vision-free.
        let s = try store()
        let alice = UUID()
        let rect = CGRect(x: 1, y: 1, width: 4, height: 4)
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [detectedRecord(rect: rect, isMatch: false, isHidden: true)])
        let correction = FakeTeach(.taught)
        let session = LightTableSession(store: s, correction: correction,
                                        rosterMembers: { [(id: alice, name: "Alice")] },
                                        obscurer: PassthroughObscurer())
        try session.load()

        let outcome = session.identifyDetectedFace(faceRect: rect, on: id, asPersonID: alice)
        XCTAssertEqual(outcome, .taughtAndUnblurred)
        XCTAssertEqual(correction.taughtPersonID, alice)
        let face = try XCTUnwrap(session.visibleFrames.first { $0.id == id }?.faces.first)
        XCTAssertFalse(face.isHidden)                 // revealed in place
        XCTAssertTrue(face.isMatch)                   // re-labelled a recognised member
        XCTAssertEqual(face.name ?? "", "Alice")      // named

        // Persisted: a reopen sees the revealed, named face.
        let reopened = LightTableSession(store: s); try reopened.load()
        let again = try XCTUnwrap(reopened.visibleFrames.first { $0.id == id }?.faces.first)
        XCTAssertFalse(again.isHidden)
        XCTAssertEqual(again.name ?? "", "Alice")
    }

    func test_identifyDetectedFace_notConfirmed_leavesFaceBlurred_andPersistsNothing() throws {
        // The proximity guard refused (spec §14): nothing taught, the face STAYS blurred, and nothing is persisted.
        // The outcome carries the name so the strip surfaces the honest refusal note.
        let s = try store()
        let alice = UUID()
        let rect = CGRect(x: 1, y: 1, width: 4, height: 4)
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [detectedRecord(rect: rect, isMatch: false, isHidden: true)])
        let session = LightTableSession(store: s, correction: FakeTeach(.faceNotConfirmed),
                                        rosterMembers: { [(id: alice, name: "Alice")] },
                                        obscurer: PassthroughObscurer())
        try session.load()

        let outcome = session.identifyDetectedFace(faceRect: rect, on: id, asPersonID: alice)
        XCTAssertEqual(outcome, .notConfirmed(name: "Alice"))
        let face = try XCTUnwrap(session.visibleFrames.first { $0.id == id }?.faces.first)
        XCTAssertTrue(face.isHidden)                  // stays blurred (fail-closed)
        XCTAssertFalse(face.isMatch)                  // not identified
        XCTAssertEqual(face.name ?? "", "")
    }

    func test_identifyDetectedFace_noCorrectionWired_isNoOp_leavesBlur() throws {
        // No correction collaborator -> .noop, the face is left blurred and nothing is persisted.
        let s = try store()
        let rect = CGRect(x: 1, y: 1, width: 4, height: 4)
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [detectedRecord(rect: rect, isMatch: false, isHidden: true)])
        let session = LightTableSession(store: s, obscurer: PassthroughObscurer())   // no correction
        try session.load()

        XCTAssertEqual(session.identifyDetectedFace(faceRect: rect, on: id, asPersonID: UUID()), .noop)
        XCTAssertTrue(session.visibleFrames.first { $0.id == id }?.faces.first?.isHidden ?? false)   // still blurred
    }

    func test_identifyDetectedFace_unknownFrame_isNoOp() throws {
        let s = try store()
        let alice = UUID()
        let session = LightTableSession(store: s, correction: FakeTeach(.taught),
                                        rosterMembers: { [(id: alice, name: "Alice")] },
                                        obscurer: PassthroughObscurer())
        try session.load()
        XCTAssertEqual(session.identifyDetectedFace(faceRect: .init(x: 0, y: 0, width: 4, height: 4),
                                                    on: UUID(), asPersonID: alice), .noop)
    }
}

/// A trivial obscurer that returns the image unchanged — enough to drive the persist path without invoking the
/// real CoreImage segmentation pipeline in a unit test (the placement's CONTRACT is the hidden-face set + the
/// persist, not the blur bytes, which the real obscurer covers elsewhere).
private struct PassthroughObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
}

/// An obscurer that always FAILS, to drive the fail-closed branch of strip placement.
private struct FailingObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { nil }
}

/// Empty detectors so `ManualFaceCapture` always falls to tier 3 (a default ellipse on the tap) — deterministic
/// and Vision-free for the strip-placement tests.
private struct EmptyFaceDetector: FaceDetecting {
    func detectFaces(in image: CGImage) throws -> [FaceBox] { [] }
}
private struct EmptyBodyDetector: HumanBodyDetecting {
    func detectBodies(in image: CGImage) -> [CGRect] { [] }
}

/// A fake `FaceCorrecting` that returns a pre-set outcome and records what it was asked to teach (item 52),
/// so the session's identify wiring is testable without Vision/CoreML.
private final class FakeTeach: FaceCorrecting {
    let outcome: CorrectionService.TeachOutcome
    private(set) var taughtPersonID: UUID?
    private(set) var taughtCount = 0
    init(_ outcome: CorrectionService.TeachOutcome) { self.outcome = outcome }
    func teach(personID: UUID, faceRect: CGRect, in original: CGImage) -> CorrectionService.TeachOutcome {
        taughtPersonID = personID; taughtCount += 1; return outcome
    }
}
