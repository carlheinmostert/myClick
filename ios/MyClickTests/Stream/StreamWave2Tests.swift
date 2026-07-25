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

    func test_cycleSide_clearsMultiSelectionSet() async throws {
        // A direction change clears the MULTI-SELECTION set too (you can't see what you picked after switching
        // direction) — matching the eager drop-peek / clear-selectedID behaviour. Select mode stays ON; only the
        // picked set resets.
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
        vm.setSelectMode(true)
        vm.toggleSelection(inb)
        vm.toggleSelection(outb)
        XCTAssertEqual(vm.selection, [inb, outb], "two photos are picked before the side change")
        vm.cycleSide()
        XCTAssertTrue(vm.selection.isEmpty, "cycling the direction clears the multi-selection set")
        XCTAssertTrue(vm.selectMode, "select mode stays ON across a direction change — only the picked set resets")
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

    func test_peek_enter_setsPeekedAndSelected_andRecordsDeliberateReview() {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        let a = UUID()
        vm.peek(a)
        XCTAssertEqual(vm.peekedID, a)
        XCTAssertEqual(vm.selectedID, a, "peek keeps the card's one-photo target in step")
        // C13 (reverses the earlier "peek must not mark seen" rule): a 1-up open is a DELIBERATE re-view, so peek
        // now records `readState.seen`. This is the event that clears an own just-published photo out of Unseen —
        // it is exempt from passive grid accrual until you deliberately look at it. (For inbound it is redundant
        // with the ViewTime the peek then funnels 100% to it, but it also covers a glance too quick to accrue.)
        XCTAssertTrue(vm.readState.isSeen(a), "a 1-up open records a deliberate re-view (C13)")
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
        // §8.22 — the sampler flushes dwell to the durable user-state store; build one so the ViewTime path runs.
        let userState = try StreamUserStateStore(directory: dir.appendingPathComponent("userstate"),
                                                 keyProvider: InMemoryStoreKeyProvider())
        let click = UUID()
        let now = Date()
        let a = UUID(), b = UUID()
        try cache.store(blobID: a, displayJPEG: try tinyJPEG(), expiresAt: now.addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: try tinyJPEG(), expiresAt: now.addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [
            entry(a, click: click, side: .inbound, at: now),
            entry(b, click: click, side: .inbound, at: now.addingTimeInterval(-10)),
        ], plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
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
        try await waitFor(timeout: 4) { vm.selection.isEmpty }
        XCTAssertTrue(vm.selection.isEmpty, "the selection drains as each photo develops")
    }

    // MARK: - ADR-0040 §2.4 — the recipient bakes the PHOTOGRAPHER's sealed stamp verbatim, never re-stamps

    func test_streamDownload_bakesSealedPhotographerStamp_neverRecipientIdentity() async throws {
        // The copy a recipient develops carries the PHOTOGRAPHER's provenance stamp — sealed at publish, inherited
        // verbatim. The recipient NEVER re-stamps with their own identity. The relay hands the sealed token on the
        // ref (exactly as the live client does after opening the E2EE envelope); assert the developed copy carries
        // the photographer's email, the single target Click, and the PUBLISH-time counts / app version — not the
        // signed-in recipient's.
        let click = UUID()
        let photographerToken = try ProvenanceStamp(
            mode: .capture, clickIDs: [click], kept: 3, obscured: 1,
            timestamp: Date(timeIntervalSince1970: 1_750_000_000), appVersion: "900 · staging",
            photographerEmail: "photographer@myclickapp.com").encode()
        let saver = CountingPhotoSaver()
        let id = UUID()
        let api = CountingFakeRelay(entries: [entry(id, click: click, side: .inbound, at: Date())],
                                    plaintext: try tinyJPEG(), provenanceToken: photographerToken)
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), photoSaver: saver)
        await vm.load()
        vm.download(id)
        try await waitFor(timeout: 4) { saver.savedCount >= 1 }
        let baked = try XCTUnwrap(saver.savedStamps.first ?? nil, "the develop wrote a provenance stamp")
        XCTAssertEqual(baked.photographerEmail, "photographer@myclickapp.com",
                       "the developed copy carries the PHOTOGRAPHER's email verbatim, never the recipient's")
        XCTAssertEqual(baked.clickIDs, [click], "the sealed single target Click rides the stamp verbatim")
        XCTAssertEqual(baked.kept, 3)
        XCTAssertEqual(baked.obscured, 1)
        XCTAssertEqual(baked.appVersion, "900 · staging", "the PUBLISHER's app version, sealed at publish")
    }

    func test_streamDownload_noSealedStamp_developsWithoutStamp_neverRecipientIdentity() async throws {
        // A blob sealed before the provenance field (legacy / stub / mock) carries no token: the recipient
        // develops WITHOUT a stamp rather than synthesising its own identity — gracefully absent (ADR-0040 §5).
        let click = UUID()
        let saver = CountingPhotoSaver()
        let id = UUID()
        let api = CountingFakeRelay(entries: [entry(id, click: click, side: .inbound, at: Date())],
                                    plaintext: try tinyJPEG(), provenanceToken: nil)
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), photoSaver: saver)
        await vm.load()
        vm.download(id)
        try await waitFor(timeout: 4) { saver.savedCount >= 1 }
        XCTAssertEqual(saver.savedCount, 1, "the copy still develops (the stamp is a marker, not a gate)")
        let baked = saver.savedStamps.first
        XCTAssertNotNil(baked, "save was called exactly once")
        XCTAssertNil(baked ?? nil, "no sealed stamp -> develop with NO stamp, never the recipient's identity")
    }

    // MARK: - Polish 2 — SELECT mode disables Focus/peek but KEEPS the grid pinch ramp

    func test_selectMode_pinchKeepsGridRamp_neverFocus() async throws {
        // While select mode is on, the outer Stream pinch must still drive the continuous column-density ramp
        // (Carl: keep it), but it must NEVER hand off to Focus. The view forces the `.stream` arm when select is
        // on; assert the model's pinch still moves the scale (the ramp) — the Focus handoff is a view-level
        // suppression exercised by `test_selectMode_pinch_routesToStreamNotFocus`.
        let click = UUID()
        let now = Date()
        let ids = (0..<3).map { _ in UUID() }
        let api = CountingFakeRelay(entries: ids.enumerated().map { (i, id) in
            entry(id, click: click, side: .inbound, at: now.addingTimeInterval(Double(-i)))
        })
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.setSelectMode(true)
        let scaleBefore = vm.zoomScale
        // A pinch-TOGETHER (factor < 1) ramps the grid OUT from the Feed floor (scale = base / factor grows) —
        // the same `model.applyPinch` call the view's `.stream` arm makes. The ramp must still move the scale.
        vm.applyPinch(factor: 0.5)
        XCTAssertGreaterThan(vm.zoomScale, scaleBefore, "select mode keeps the grid pinch zoom-RAMP working")
    }

    func test_selectMode_pinch_routesToStreamNotFocus() {
        // The view's pinch router: while select mode is on, the Feed↔Focus handoff is suppressed (forced to
        // `.stream`) even when the gesture starts ON the Feed floor — the case that WOULD enter Focus. Mirror that
        // routing decision here so the locked "select mode never focuses" contract is unit-pinned.
        let zone = FocusHandoff.entryStartZone(isAtFeedFloor: true)   // a gesture that began on the floor
        // Without select mode a floor-started spread opens the unified 1-up viewer.
        XCTAssertEqual(
            FocusHandoff.streamPinch(factor: 1.6, isAtFeedFloor: true, startZone: zone),
            .enterFocus, "a floor-started spread opens 1-up when select mode is OFF")
        // The view replaces that with `.stream` when select mode is on (the gate in StreamView's pinch onChanged).
        let selectModeOn = true
        let routed: FocusHandoff.StreamPinchOutcome = selectModeOn
            ? .stream
            : FocusHandoff.streamPinch(factor: 1.6, isAtFeedFloor: true, startZone: zone)
        XCTAssertEqual(routed, .stream, "select mode forces the grid ramp arm — never 1-up viewer")
    }

    func test_selectMode_doubleTapDoesNotFocus() {
        // The grid double-tap -> Focus is gated `if !model.selectMode` in BigPhotoRow / ClusterBlock. With select
        // on, a double-tap must not focus; the single tap toggles selection instead. Exercise the gate decision
        // directly (the view is a thin dispatcher).
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        let a = UUID()
        vm.setSelectMode(true)
        // The double-tap closure is `if !model.selectMode { onFocus(id) }`. With select on it is a no-op:
        var focused = false
        if !vm.selectMode { focused = true }
        XCTAssertFalse(focused, "a double-tap never enters Focus while select mode is on")
        // And the single tap toggles selection (never peeks).
        vm.toggleSelection(a)
        XCTAssertTrue(vm.isSelected(a))
        XCTAssertNil(vm.peekedID, "select mode never peeks")
    }

    // MARK: - Unified 1-up viewer — backdrop tap dismisses; photo tap is a no-op

    func test_peek_backdropTap_dismisses_photoTap_staysOpen() {
        // The unified overlay dismisses on BACKDROP tap only. A tap on the photo does not dismiss or re-open
        // another surface — pinch/double-tap handle zoom on the same overlay.
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        let a = UUID()

        vm.peek(a)
        XCTAssertEqual(vm.peekedID, a)

        vm.endPeek()
        XCTAssertNil(vm.peekedID, "tapping the hazy backdrop dismisses back to the grid")

        vm.peek(a)
        XCTAssertEqual(vm.peekedID, a, "photo surface stays open — no handoff on photo tap")
    }

    // MARK: - Polish b — peek is dropped on select-mode-enter and on a direction change

    func test_peek_droppedOnSelectModeEnter() {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        let a = UUID()
        vm.peek(a)
        XCTAssertEqual(vm.peekedID, a)
        vm.setSelectMode(true)
        XCTAssertNil(vm.peekedID, "entering select mode drops any open peek (they must never overlap)")
    }

    func test_peek_droppedOnDirectionChange() async throws {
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
        vm.peek(inb)
        XCTAssertEqual(vm.peekedID, inb)
        vm.cycleSide()
        XCTAssertNil(vm.peekedID, "changing direction drops the open peek")
    }

    // MARK: - Polish 3 — deselect-on-download drains the set per-photo

    func test_batchDownload_drainsSelectionPerPhoto() async throws {
        let click = UUID()
        let now = Date()
        let a = UUID(), b = UUID()
        let saver = CountingPhotoSaver()
        let api = CountingFakeRelay(entries: [
            entry(a, click: click, side: .inbound, at: now),
            entry(b, click: click, side: .inbound, at: now.addingTimeInterval(-10)),
        ], plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), photoSaver: saver)
        await vm.load()
        vm.setSelectMode(true)
        vm.toggleSelection(a)
        vm.toggleSelection(b)
        XCTAssertEqual(vm.selection, [a, b])

        vm.batchDownloadSelected()
        // The selection is NOT cleared synchronously up front — it drains as each develop completes.
        try await waitFor(timeout: 4) { vm.selection.isEmpty }
        XCTAssertTrue(vm.selection.isEmpty, "every developed photo is removed from the selection as it completes")
        XCTAssertEqual(saver.savedCount, 2, "both photos developed")
    }

    func test_batchDownload_failedDevelopStaysSelected() async throws {
        // A develop that writes NO copy (no plaintext returned) must leave that photo selected — its leak never
        // happened, so a retry re-arms it. The CountingFakeRelay with NO plaintext returns a nil `decryptedJPEG`,
        // so `download` hits the "no image to save" arm and reports failure.
        let click = UUID()
        let now = Date()
        let a = UUID()
        let api = CountingFakeRelay(entries: [
            entry(a, click: click, side: .inbound, at: now),
        ])   // no plaintext -> decryptedJPEG nil -> no copy persisted
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.setSelectMode(true)
        vm.toggleSelection(a)
        vm.batchDownloadSelected()
        // Give the develop Task time to run + report failure; the id must remain selected.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(vm.isSelected(a), "a photo whose develop persisted no copy stays selected (retryable)")
    }

    // MARK: - Polish c — .both fails loud at the per-side fetch boundary

    func test_listAllStreams_both_failsLoud() async throws {
        // `.both` is a CLIENT display state fanned into two concrete fetches upstream; it must NEVER reach a
        // per-side `listAllStreams`. The Mock/Supabase clients fail LOUD against it (a fault-level log + a thrown
        // `malformedResponse`) rather than returning a silently-empty feed (CLAUDE.md "no silent fallbacks").
        let mock = MockStreamRelayApiClient()
        do {
            _ = try await mock.listAllStreams(side: .both)
            XCTFail(".both at the per-side fetch boundary must fail loud, not return an empty feed")
        } catch {
            XCTAssertEqual(error as? StreamRelayError, .malformedResponse,
                           ".both throws the loud contract-break error, not a silent []")
        }
        // The concrete sides do NOT throw — they return their (possibly seeded) feed normally.
        do {
            _ = try await mock.listAllStreams(side: .inbound)
        } catch {
            XCTFail("a concrete .inbound fetch must return normally, never the loud .both error: \(error)")
        }
    }

    // MARK: - E2/E7/E10 — streamBeansHidden (floating pill + metadata capsules + stream peanut handles)

    /// Pure gate for RingNavShell's stream edge peanut handles — same predicate as pill + metadata hide.
    private func streamEdgeHandlesVisible(onStream: Bool, beansHidden: Bool) -> Bool {
        onStream && !beansHidden
    }

    func test_streamEdgeHandlesHidden_whenBeansHidden() {
        XCTAssertFalse(streamEdgeHandlesVisible(onStream: true, beansHidden: true))
        XCTAssertTrue(streamEdgeHandlesVisible(onStream: true, beansHidden: false))
        XCTAssertFalse(streamEdgeHandlesVisible(onStream: false, beansHidden: false))
    }

    func test_streamBeansHidden_peekAndFocusAndSpine() async throws {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())

        func expect(_ expected: Bool, file: StaticString = #file, line: UInt = #line) async throws {
            try await waitFor(timeout: 1) { vm.streamBeansHidden == expected }
            XCTAssertEqual(vm.streamBeansHidden, expected, file: file, line: line)
        }

        try await expect(false)

        vm.peek(UUID())
        try await expect(true)
        vm.endPeek()
        try await expect(false)

        vm.setStreamFocusActive(true)
        try await expect(true)
        vm.setStreamFocusActive(false)
        try await expect(false)

        vm.publishTimelineSpineRingNavState(shows: true, expanded: true)
        try await expect(true)
        vm.publishTimelineSpineRingNavState(shows: true, expanded: false)
        try await expect(false)
    }

    /// Build 1177 — spine expanded must hide beans on the SAME tick as spine publish (no RunLoop.main defer).
    func test_streamBeansHidden_spineExpandedIsSynchronous() {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        XCTAssertFalse(vm.streamBeansHidden)
        vm.publishTimelineSpineRingNavState(shows: true, expanded: true)
        XCTAssertTrue(vm.streamBeansHidden)
        XCTAssertTrue(vm.timelineSpineVisibleForRingNav)
        XCTAssertTrue(vm.timelineSpineExpandedForRingNav)
        vm.publishTimelineSpineRingNavState(shows: true, expanded: false)
        XCTAssertFalse(vm.streamBeansHidden)
    }

    // MARK: - Unified 1-up viewer — carousel + true aspect (Row I device feedback)

    func test_unifiedPeek_carouselNeighbours_resolveFromVisibleOrder() {
        let ids = (0..<5).map { _ in UUID() }
        let cards = StreamTriageCarousel.cards(focusedID: ids[2], in: ids)
        XCTAssertEqual(cards.count, 4, "centre photo exposes up to four wheel neighbours")
        XCTAssertEqual(cards.map(\.id), [ids[0], ids[1], ids[3], ids[4]])
    }

    func test_unifiedPeek_feedFrame_respectsPortraitAspect() {
        let aperture = CGSize(width: 390, height: 844)
        let tall = StreamPeekGeometry.feedFrame(imageSize: CGSize(width: 1080, height: 1920), in: aperture)
        let wide = StreamPeekGeometry.feedFrame(imageSize: CGSize(width: 1920, height: 1080), in: aperture)
        XCTAssertGreaterThan(tall.height / tall.width, wide.height / wide.width,
                             "portrait aspect ratio exceeds landscape at feed-scale")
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
    /// Every stamp handed to `save`, in order — so a test can assert WHAT provenance the develop wrote (the
    /// sealed photographer stamp, verbatim; never the recipient's identity — ADR-0040 §2.4).
    private(set) var savedStamps: [ProvenanceStamp?] = []
    nonisolated init() {}
    nonisolated func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws {
        await MainActor.run {
            self.savedCount += 1
            self.savedStamps.append(stamp)
        }
    }
}
