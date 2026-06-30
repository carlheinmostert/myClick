import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MyClick

/// Stream wave 2 (items 4 + 5 + the toolbar toggles). Pure-logic + view-model coverage, no SwiftUI host:
///   - `StreamSide.both` shows BOTH directions in the merged feed.
///   - The DIRECTION tri-state cycle order + `.both` default.
///   - SELECT mode: a select-ON tap multi-selects while a select-OFF tap peeks.
///   - PEEK: enter / flip (swipe up-down) / exit-preserves-zoom + exclusive ViewTime via the peeked id.
///   - BATCH DOWNLOAD requires the confirm (two-tap arm-confirm gate) before it develops.
@MainActor
final class StreamWave2Tests: XCTestCase {

    override func setUpWithError() throws {
        // Deterministic Stream state regardless of any persisted UserDefaults from a prior sim run.
        AppSettings.storeStreamSide(.both)
        AppSettings.storeStreamHiddenClicks([])
        AppSettings.storeStreamHeartFilter(false)
    }

    // MARK: Fixtures

    private func entry(_ id: BlobID, click: ClickID, side: StreamSide, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: side, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
    }

    /// A 4x4 white JPEG so a fetched ciphertext "decrypts" to a real `UIImage` the batch develop can save.
    private func tinyJPEG() throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let cg = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    // MARK: - StreamSide — the tri-state cycle + the merged feed

    func test_directionCycle_order_BothInOutBoth() {
        // Each tap advances Both -> In -> Out -> Both (item 5).
        XCTAssertEqual(StreamSide.both.nextInCycle, .inbound)
        XCTAssertEqual(StreamSide.inbound.nextInCycle, .outbound)
        XCTAssertEqual(StreamSide.outbound.nextInCycle, .both)
    }

    func test_directionDefault_isBoth() {
        // The default the direction button rests on is the merged feed.
        XCTAssertEqual(AppSettings.storedStreamSide(), .both)
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        XCTAssertEqual(vm.side, .both, "a fresh model defaults to the merged .both feed")
    }

    func test_directionGlyphs_perState() {
        XCTAssertEqual(StreamSide.both.directionGlyph, "arrow.up.arrow.down")
        XCTAssertEqual(StreamSide.inbound.directionGlyph, "arrow.down")
        XCTAssertEqual(StreamSide.outbound.directionGlyph, "arrow.up")
    }

    func test_both_showsBothDirections() async throws {
        let click = UUID()
        let now = Date()
        let inb = UUID(), outb = UUID()
        let api = CountingFakeRelay(entries: [
            entry(inb, click: click, side: .inbound, at: now),
            entry(outb, click: click, side: .outbound, at: now.addingTimeInterval(-10)),
        ])
        AppSettings.storeStreamSide(.both)
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()

        let ids = Set(vm.visible.map(\.id))
        XCTAssertTrue(ids.contains(inb), ".both shows the inbound photo")
        XCTAssertTrue(ids.contains(outb), ".both shows the outbound photo")
        XCTAssertEqual(vm.visible.count, 2, "the merged feed shows BOTH directions, newest-first")
        XCTAssertEqual(vm.visible.first?.id, inb, "merged feed is newest-first")
    }

    func test_inboundOnly_hidesOutbound() async throws {
        let click = UUID()
        let now = Date()
        let inb = UUID(), outb = UUID()
        let api = CountingFakeRelay(entries: [
            entry(inb, click: click, side: .inbound, at: now),
            entry(outb, click: click, side: .outbound, at: now),
        ])
        AppSettings.storeStreamSide(.inbound)
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        let ids = Set(vm.visible.map(\.id))
        XCTAssertTrue(ids.contains(inb))
        XCTAssertFalse(ids.contains(outb), "the inbound-only filter hides outbound photos")
    }

    func test_cycleSide_clearsSelectionAndReloads() async throws {
        let click = UUID()
        let now = Date()
        let inb = UUID(), outb = UUID()
        let api = CountingFakeRelay(entries: [
            entry(inb, click: click, side: .inbound, at: now),
            entry(outb, click: click, side: .outbound, at: now),
        ])
        AppSettings.storeStreamSide(.both)
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.selectedID = inb
        vm.cycleSide()
        XCTAssertEqual(vm.side, .inbound, "one cycle from .both lands on .inbound")
        XCTAssertNil(vm.selectedID, "cycling the direction clears the single selection")
    }

    // MARK: - SELECT mode — tap multi-selects (on) vs peeks (off)

    func test_selectMode_toggleSelectionBuildsSet() {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        let a = UUID(), b = UUID()
        vm.setSelectMode(true)
        vm.toggleSelection(a)
        vm.toggleSelection(b)
        XCTAssertEqual(vm.selection, [a, b])
        vm.toggleSelection(a)
        XCTAssertEqual(vm.selection, [b], "a second tap removes it from the selection set")
        XCTAssertTrue(vm.isSelected(b))
        XCTAssertFalse(vm.isSelected(a))
    }

    func test_selectMode_off_clearsSelection() {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        let a = UUID()
        vm.setSelectMode(true)
        vm.toggleSelection(a)
        XCTAssertFalse(vm.selection.isEmpty)
        vm.setSelectMode(false)
        XCTAssertTrue(vm.selection.isEmpty, "turning select mode OFF clears the in-progress multi-selection")
    }

    func test_selectOnTap_multiSelects_selectOffTap_peeks() {
        // The view routes a thumb's single tap as `selectMode ? toggleSelection : peek`. Exercise both branches
        // directly on the model (the view is a thin dispatcher over these two).
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        let a = UUID()

        // SELECT ON: a tap multi-selects, does NOT peek.
        vm.setSelectMode(true)
        vm.toggleSelection(a)
        XCTAssertTrue(vm.isSelected(a))
        XCTAssertNil(vm.peekedID, "a select-ON tap multi-selects, it does NOT peek")

        // SELECT OFF: a tap peeks, does NOT add to the selection.
        vm.setSelectMode(false)            // clears the set
        vm.peek(a)
        XCTAssertEqual(vm.peekedID, a, "a select-OFF tap peeks the photo")
        XCTAssertTrue(vm.selection.isEmpty, "a select-OFF tap does NOT multi-select")
    }

    // MARK: - PEEK — enter / flip / exit-preserves-zoom + exclusive ViewTime

    func test_peek_enter_setsPeekedAndSelected() {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        let a = UUID()
        vm.peek(a)
        XCTAssertEqual(vm.peekedID, a)
        XCTAssertEqual(vm.selectedID, a, "peek keeps the card's one-photo target in step")
        XCTAssertTrue(vm.readState.isSeen(a), "peeking marks the photo seen")
    }

    func test_peek_exit_preservesZoom() async throws {
        let click = UUID()
        let now = Date()
        let ids = (0..<3).map { i in UUID() }
        let api = CountingFakeRelay(entries: ids.enumerated().map { (i, id) in
            entry(id, click: click, side: .inbound, at: now.addingTimeInterval(Double(-i)))
        })
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        // Zoom OUT to a coarser rung, then peek + exit. The zoom scale must be untouched.
        vm.setRung(2)
        let rungBefore = vm.visibleRung
        let scaleBefore = vm.zoomScale
        vm.peek(ids[0])
        vm.endPeek()
        XCTAssertNil(vm.peekedID)
        XCTAssertEqual(vm.visibleRung, rungBefore, "tapping out of peek returns to the SAME zoom rung")
        XCTAssertEqual(vm.zoomScale, scaleBefore, "the continuous zoom scale is preserved across a peek")
    }

    func test_peekNeighbour_flipsThroughVisibleOrder() async throws {
        let click = UUID()
        let now = Date()
        // newest-first: id0 (newest) ... id2 (oldest)
        let id0 = UUID(), id1 = UUID(), id2 = UUID()
        let api = CountingFakeRelay(entries: [
            entry(id0, click: click, side: .inbound, at: now),
            entry(id1, click: click, side: .inbound, at: now.addingTimeInterval(-10)),
            entry(id2, click: click, side: .inbound, at: now.addingTimeInterval(-20)),
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.peek(id0)
        // .older walks toward the bottom of the feed (higher index).
        XCTAssertTrue(vm.peekNeighbour(.older))
        XCTAssertEqual(vm.peekedID, id1, "flipping older moves down the feed")
        XCTAssertTrue(vm.peekNeighbour(.older))
        XCTAssertEqual(vm.peekedID, id2)
        // At the oldest end there is no older neighbour.
        XCTAssertFalse(vm.peekNeighbour(.older))
        XCTAssertEqual(vm.peekedID, id2, "no older neighbour leaves the peek in place")
        // .newer walks back up.
        XCTAssertTrue(vm.peekNeighbour(.newer))
        XCTAssertEqual(vm.peekedID, id1)
    }

    func test_peek_accruesViewTimeExclusively() async throws {
        // While peeking, the whole eligible second goes to the peeked id alone (item 4). The sampler reads
        // `effectiveAreaShares` (private), so assert the OBSERVABLE consequence: after a peek + a sampler tick,
        // ONLY the peeked id accrued. We drive the public ViewTime path via the display-cache-backed model.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("peek-vt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = try StreamDisplayCacheStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        let click = UUID()
        let now = Date()
        let a = UUID(), b = UUID()
        try cache.store(blobID: a, displayJPEG: try tinyJPEG(), expiresAt: now.addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: try tinyJPEG(), expiresAt: now.addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [
            entry(a, click: click, side: .inbound, at: now),
            entry(b, click: click, side: .inbound, at: now.addingTimeInterval(-10)),
        ], plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        // Feed BOTH photos full on-screen area (as a two-row feed would), so without a peek both would accrue.
        vm.setVisibleBlocks([ViewTimeBlockShare(members: [a], share: 0.5, height: 100),
                             ViewTimeBlockShare(members: [b], share: 0.5, height: 100)])
        // Now PEEK a — the exclusive accrual must funnel the whole second to `a`.
        vm.peek(a)
        // Open the gates so the sampler is eligible, then let it tick.
        vm.setStreamOnScreen(true); vm.setAppActive(true); vm.setDeviceUnlocked(true)
        try await waitFor(timeout: 4) { vm.viewTimeSeconds(a) > 0 }
        XCTAssertGreaterThan(vm.viewTimeSeconds(a), 0, "the peeked photo accrues ViewTime")
        XCTAssertEqual(vm.viewTimeSeconds(b), 0,
                       "ONLY the peeked id accrues while peeking — the hazy grid behind it earns nothing")
    }

    // MARK: - BATCH DOWNLOAD — requires the arm-confirm

    func test_batchDownload_requiresConfirm() async throws {
        // The leak boundary: a FIRST tap on the batch-download tile only ARMS (no develop); the SECOND tap on the
        // already-armed tile FIRES. Drive the pure `ActionGate` the FloatingToolPill uses for the stream tiles.
        let armed = ActionGate.tap(isArmed: false, isEnabled: true)
        XCTAssertEqual(armed, .arm, "the first tap on the batch-download tile only ARMS — it must not develop")
        let fired = ActionGate.tap(isArmed: true, isEnabled: true)
        XCTAssertEqual(fired, .fire, "the second tap on the armed tile fires the batch develop")
        let disabled = ActionGate.tap(isArmed: false, isEnabled: false)
        XCTAssertEqual(disabled, .ignore, "an empty selection (disabled) can't arm")
    }

    func test_batchDownload_developsEverySelected() async throws {
        let click = UUID()
        let now = Date()
        let a = UUID(), b = UUID(), c = UUID()
        let saver = CountingPhotoSaver()
        let api = CountingFakeRelay(entries: [
            entry(a, click: click, side: .inbound, at: now),
            entry(b, click: click, side: .inbound, at: now.addingTimeInterval(-10)),
            entry(c, click: click, side: .inbound, at: now.addingTimeInterval(-20)),
        ], plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), photoSaver: saver)
        await vm.load()
        vm.setSelectMode(true)
        vm.toggleSelection(a)
        vm.toggleSelection(c)
        XCTAssertEqual(vm.batchDownloadCount, 2, "two photos picked")

        vm.batchDownloadSelected()
        try await waitFor(timeout: 4) { saver.savedCount >= 2 }
        XCTAssertEqual(saver.savedCount, 2, "the batch develops EVERY selected photo")
        XCTAssertTrue(vm.selection.isEmpty, "the selection clears once the batch is dispatched")
    }

    // MARK: helpers

    private func waitFor(timeout: TimeInterval = 2,
                         _ cond: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > deadline { XCTFail("waitFor timed out"); return }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
    }
}

/// A `PhotoSaving` that counts develops (the batch-download leak-boundary write), so a test can assert N
/// photos were developed without a real `PHPhotoLibrary`.
@MainActor
final class CountingPhotoSaver: PhotoSaving {
    private(set) var savedCount = 0
    nonisolated init() {}
    nonisolated func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws {
        await MainActor.run { self.savedCount += 1 }
    }
}
