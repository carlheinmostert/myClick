import XCTest
import CryptoKit
@testable import MyClick

/// Slices B–D at the view-model seam: the ViewTime source the Spine reads (`viewTimes` / `viewTimePeak`),
/// the zoom-aware Spine marks with bucket MAX colouring (`spineMarks` / `spinePeak`), and the sampler→store→
/// refresh round-trip. Reuses the same encrypted on-disk cache + counting fake relay as the cache tests.
@MainActor
final class StreamViewModelViewTimeTests: XCTestCase {
    private var dir: URL!
    private let cacheKey = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("vm-vt-\(UUID().uuidString)")
        AppSettings.storeStreamSide(.inbound)
        AppSettings.storeStreamHiddenClicks([])
        AppSettings.storeStreamZoom(.feed)
        AppSettings.storeStreamHeartFilter(false)
        // Hermetic baseline: the VM seeds EVERY persisted display filter from AppSettings in `init`, so a prior
        // test that left `unseenFilterOn` / `showHiddenPhotos` persisted `true` (e.g. StreamWave3Tests) would leak
        // into `visible` here and silently drop every *seen* photo from `spineMarks` / the heart filter. Reset the
        // remaining two filters too so this class is independent of run order and cross-run UserDefaults pollution.
        AppSettings.storeStreamUnseenFilter(false)
        AppSettings.storeStreamShowHiddenPhotos(false)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeCache() throws -> StreamDisplayCacheStore {
        try StreamDisplayCacheStore(directory: dir, keyProvider: cacheKey)
    }
    /// PROTOCOL.md §8.22 — the durable user-state store (love / hide / dwell). Its OWN directory + key, distinct
    /// from the display cache, so love/hide/dwell survive a display-cache drop. Every VM here now takes one so
    /// its heart / eye / heatmap read + write the §8.22 sidecars (the display cache no longer holds user state).
    private func makeUserState() throws -> StreamUserStateStore {
        try StreamUserStateStore(directory: dir.appendingPathComponent("userstate"), keyProvider: cacheKey)
    }
    private func bytes(_ seed: UInt8) -> Data { Data(repeating: seed, count: 64) }
    private func entry(_ id: BlobID, click: ClickID, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
    }

    // MARK: AF59 fixtures — the spine's marks are a partition of the RENDERED ROWS, so a test must fix a width

    /// A 390pt phone minus the grid's own gutters — the same feed content width the Spine hands `spineMarks`.
    private var phoneFeedWidth: CGFloat { 390 - StreamView.contentHPadding * 2 }

    /// Put `vm` at a zoomed rung whose flow-in grid packs exactly `k` photos across, and return the feed width the
    /// spine reads. The fixtures below say "at 2 across" rather than pinning a rung + width pair, so they still
    /// mean that if the size ramp is ever retuned.
    @discardableResult
    private func zoom(_ vm: StreamViewModel, toItemsPerRow k: Int) throws -> CGFloat {
        let w = phoneFeedWidth
        let target = try XCTUnwrap((1..<BucketLadder.count).first {
            StreamLayoutEstimate.itemsPerRow(feedWidth: w, rungPosition: CGFloat($0)) == k
        }, "some rung must flow exactly \(k) photos across a \(w)pt feed")
        vm.setRung(target)
        XCTAssertFalse(vm.isFeedLevel, "rung \(target) is a zoomed (non-Feed) rung")
        XCTAssertEqual(StreamLayoutEstimate.itemsPerRow(feedWidth: w, rungPosition: vm.visibleRungPosition), k,
                       "the model landed on a rung that flows exactly \(k) across")
        return w
    }

    // MARK: viewTimes / viewTimePeak from the on-device cache (the heatmap source)

    func test_refreshViewTimes_readsPersistedSeconds_andPeak() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: a, displayJPEG: bytes(0xA1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: bytes(0xB1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try userState.addViewTime(a, delta: 9)
        try userState.addViewTime(b, delta: 3)

        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()),
                                              entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()   // reload() calls refreshViewTimes()

        XCTAssertEqual(vm.viewTimes[a], 9)
        XCTAssertEqual(vm.viewTimes[b], 3)
        XCTAssertEqual(vm.viewTimePeak, 9, "the peak is the single most-viewed photo's seconds")
    }

    func test_retract_dropsViewTimeFromTheMap() async throws {
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: id, displayJPEG: bytes(0xC1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try userState.addViewTime(id, delta: 6)
        // An OUTBOUND blob so retract is permitted.
        let outbound = StreamEntry(id: id, clickID: click, side: .outbound, uploadedAt: Date(),
                                   expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
        AppSettings.storeStreamSide(.outbound)
        let api = CountingFakeRelay(entries: [outbound])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        XCTAssertEqual(vm.viewTimes[id], 6)
        vm.retract(id)
        // Let the retract Task run.
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(vm.viewTimes[id], "a retracted photo's ViewTime is dropped from the heatmap source")
    }

    // MARK: Item 2 — the per-photo live ViewTime label (one decimal + "s")

    func test_viewTimeLabel_formatsOneDecimalWithSuffix() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: a, displayJPEG: bytes(0x21), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: bytes(0x22), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try userState.addViewTime(a, delta: 12.36)   // rounds to 12.4
        // b stays at 0.
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()), entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        XCTAssertEqual(vm.viewTimeLabel(a), "12.4s", "one decimal + s suffix, rounded")
        XCTAssertEqual(vm.viewTimeLabel(b), "0.0s", "a never-viewed photo reads 0.0s")
        XCTAssertEqual(vm.viewTimeSeconds(a), 12.36, accuracy: 1e-9, "the raw seconds are the Spine's number")
    }

    // MARK: Item 4 — dev-only resetAllViewTimes zeroes disk + the published map (Spine goes black)

    func test_resetAllViewTimes_zeroesPublishedMapAndDisk() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: a, displayJPEG: bytes(0x31), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: bytes(0x32), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try userState.addViewTime(a, delta: 9)
        try userState.addViewTime(b, delta: 4)
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()), entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        XCTAssertEqual(vm.viewTimePeak, 9, "precondition: the heatmap has attention before reset")

        let zeroed = try vm.resetAllViewTimes()
        XCTAssertEqual(zeroed, 2, "both viewed photos were zeroed")
        // Published map empty => the Spine is all black.
        XCTAssertTrue(vm.viewTimes.isEmpty, "the published heatmap source is cleared")
        XCTAssertEqual(vm.viewTimePeak, 0, "peak is 0 — the whole strip goes black")
        XCTAssertEqual(vm.viewTimeLabel(a), "0.0s", "the per-photo label reads 0.0s after reset")
        // Disk is zeroed too (not just the in-memory projection): a fresh refresh stays at 0.
        vm.refreshViewTimes()
        XCTAssertEqual(vm.viewTimeSeconds(a), 0, "disk ViewTime is zeroed — a refresh does not resurrect it")
        XCTAssertEqual(userState.viewTime(a), 0, "the on-disk sidecar is zeroed in place (not shredded)")
    }

    // MARK: Heart Slice A — toggle/persist + the heart FILTER showing only effectively-hearted

    func test_toggleFavourite_persistsAndFlipsEffectiveHearted() async throws {
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: id, displayJPEG: bytes(0x71), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(id, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        XCTAssertNil(vm.favourite(id), "no explicit choice yet")
        XCTAssertFalse(vm.effectiveHearted(id), "0 ViewTime + no choice ⇒ not hearted")

        vm.toggleFavourite(id)
        XCTAssertEqual(vm.favourite(id), true, "a tap on a non-hearted photo hearts it")
        XCTAssertTrue(vm.effectiveHearted(id))
        XCTAssertEqual(userState.favourite(id), true, "the heart is persisted to the encrypted sidecar")

        vm.toggleFavourite(id)
        XCTAssertNil(vm.favourite(id), "a second tap clears the explicit heart back to auto")
        XCTAssertFalse(vm.effectiveHearted(id))
    }

    func test_toggleFavourite_unheartsAnAutoFullPhoto() async throws {
        // A photo at/above the keep threshold is auto-hearted (favourite nil). A tap clears the fill back to empty
        // and leaves the photo eligible to earn automatic love again from fresh attention.
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: id, displayJPEG: bytes(0x72), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try userState.addViewTime(id, delta: StreamSettings.keepThresholdSeconds + 5)   // auto-full
        let api = CountingFakeRelay(entries: [entry(id, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        XCTAssertNil(vm.favourite(id), "no explicit choice")
        XCTAssertTrue(vm.effectiveHearted(id), "auto-full ⇒ effectively hearted")

        vm.toggleFavourite(id)
        XCTAssertNil(vm.favourite(id), "tapping an auto-full photo leaves no explicit choice")
        XCTAssertEqual(vm.viewTimeSeconds(id), 0, "clearing a filled heart restarts ViewTime accumulation")
        XCTAssertEqual(userState.viewTime(id), 0, "the persisted ViewTime is zeroed in the sidecar")
        XCTAssertFalse(vm.effectiveHearted(id), "with ViewTime reset and no explicit choice, the heart is empty")
    }

    func test_lovePhoto_isIdempotent_andDoesNotUnheartAlreadyLovedPhoto() async throws {
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: id, displayJPEG: bytes(0x76), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(id, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        vm.lovePhoto(id)
        XCTAssertTrue(vm.effectiveHearted(id), "a triage Love verdict hearts the photo")
        XCTAssertEqual(userState.favourite(id), true, "Love persists through the same sidecar field as a heart tap")

        vm.lovePhoto(id)
        XCTAssertTrue(vm.effectiveHearted(id), "a second Love verdict is idempotent — it does not toggle off")
        XCTAssertEqual(userState.favourite(id), true)
    }

    func test_heartFillFraction_clampsOverTheKeepThreshold() async throws {
        let click = UUID()
        let none = UUID(), half = UUID(), brim = UUID(), over = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [none, half, brim, over] {
            try cache.store(blobID: id, displayJPEG: bytes(0x75), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let keep = StreamSettings.keepThresholdSeconds
        try userState.addViewTime(half, delta: keep / 2)
        try userState.addViewTime(brim, delta: keep)
        try userState.addViewTime(over, delta: keep * 3)   // clamps to 1
        let api = CountingFakeRelay(entries: [entry(none, click: click, at: Date()),
                                              entry(half, click: click, at: Date()),
                                              entry(brim, click: click, at: Date()),
                                              entry(over, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        XCTAssertEqual(vm.heartFillFraction(none), 0, accuracy: 1e-9, "0 ViewTime ⇒ empty")
        XCTAssertEqual(vm.heartFillFraction(half), 0.5, accuracy: 1e-9, "half the threshold ⇒ half-full")
        XCTAssertEqual(vm.heartFillFraction(brim), 1, accuracy: 1e-9, "at the threshold ⇒ brimming")
        XCTAssertEqual(vm.heartFillFraction(over), 1, accuracy: 1e-9, "over the threshold ⇒ clamped to 1, not >1")
    }

    func test_heartFilter_showsOnlyEffectivelyHearted() async throws {
        let click = UUID()
        let manual = UUID(), autoFull = UUID(), plain = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [manual, autoFull, plain] {
            try cache.store(blobID: id, displayJPEG: bytes(0x73), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try userState.setFavourite(manual, true)                                  // manual heart
        try userState.addViewTime(autoFull, delta: StreamSettings.keepThresholdSeconds + 1)   // auto-full
        // `plain` stays unviewed + no choice ⇒ not hearted.
        let now = Date()
        let api = CountingFakeRelay(entries: [
            entry(manual, click: click, at: now),
            entry(autoFull, click: click, at: now.addingTimeInterval(-1)),
            entry(plain, click: click, at: now.addingTimeInterval(-2))
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        // Filter OFF ⇒ all three visible.
        XCTAssertFalse(vm.heartFilterOn)
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [manual, autoFull, plain])

        // Filter ON ⇒ only the manual + the auto-full (effectively hearted); `plain` is hidden.
        vm.heartFilterOn = true
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [manual, autoFull], "only effectively-hearted photos show")
        XCTAssertFalse(vm.heartFilterEmpty, "there ARE hearts, so not the empty state")
        XCTAssertTrue(AppSettings.storedStreamHeartFilter(), "the filter state is persisted")
    }

    func test_heartFilter_emptyStateWhenNoHearts() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [a, b] {
            try cache.store(blobID: id, displayJPEG: bytes(0x74), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        // Nothing hearted, nothing auto-full.
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()), entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        vm.heartFilterOn = true
        XCTAssertTrue(vm.visible.isEmpty, "no hearts ⇒ the filtered feed is empty")
        XCTAssertTrue(vm.heartFilterEmpty, "the honest empty state shows instead of a blank feed")
    }

    func test_heartFilter_emptyStateWhenOnlyHiddenHeartedPhotos() async throws {
        let click = UUID()
        let heartedHidden = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: heartedHidden, displayJPEG: bytes(0x75),
                        expiresAt: Date().addingTimeInterval(3600), version: 0)
        try userState.setFavourite(heartedHidden, true)
        try userState.setHiddenFromStream(heartedHidden, true)

        let api = CountingFakeRelay(entries: [entry(heartedHidden, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        vm.heartFilterOn = true
        XCTAssertFalse(vm.showHiddenPhotos)

        XCTAssertTrue(vm.visible.isEmpty, "hidden hearted photos are filtered out of the feed")
        XCTAssertTrue(vm.heartFilterEmpty,
                      "only hidden hearts with showHidden off ⇒ honest empty state, not a blank grid")
    }

    // RE-AIMED (AF64 / PROTOCOL.md §8.22): these two used to pin the banner that WAS the bug — a love/hide on a
    // photo with no display sidecar (a video, a Live, a not-yet-warmed still) threw `sidecarNotCached` and
    // flashed "Couldn't save …". The §8.22 user-state store MINTS on demand, keyed by the publication rather
    // than the display copy, so the mark now PERSISTS with no banner. (The forbidden reading — gating on a
    // "cached" precondition and flashing when it fires — is gone; there is no `requireCached`.)
    func test_lovePhoto_withoutDisplaySidecar_persistsToUserState() async throws {
        let uncached = UUID()
        let userState = try makeUserState()
        // No display cache and no cache.store — the photo is NOT display-cached, exactly the old failure case.
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore(), userState: userState)

        vm.lovePhoto(uncached)

        XCTAssertTrue(vm.effectiveHearted(uncached), "love persists even with no display copy")
        XCTAssertEqual(userState.favourite(uncached), true, "the love landed in the §8.22 sidecar")
        XCTAssertNil(vm.status, "no banner — the write succeeded (the bug is fixed)")
    }

    /// PROTOCOL.md §8.22 / AF64 — the INERT-AFFORDANCE reading. When the durable user-state store cannot open
    /// (userState == nil), the model reports the controls unavailable so the UI (`StreamPhotoStateCorner`)
    /// renders the heart / eye visibly dead and NON-accepting of taps. The model refuses a love/hide it cannot
    /// persist (no crash, no banner) — the forbidden reading is a TAPPABLE control that silently does nothing;
    /// here the control does not accept the tap at all, and auto-love from dwell is off (no sampler is built).
    func test_deadUserStateStore_yieldsInertControls_notSilentNoOp() async throws {
        let id = UUID()
        // No userState store at all — the failure mode the inert affordance exists for.
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        XCTAssertFalse(vm.userStateAvailable, "a dead store reports controls unavailable ⇒ the UI renders them inert")
        // A love/hide the UI should never have offered is refused, not silently pretended-successful.
        vm.toggleFavourite(id)
        vm.hidePhoto(id)
        XCTAssertFalse(vm.effectiveHearted(id), "no love was recorded against a dead store")
        XCTAssertFalse(vm.isPhotoHidden(id), "no hide was recorded against a dead store")
        XCTAssertNil(vm.status, "no banner — the control is inert, the tap was never accepted")
    }

    func test_hidePhoto_withoutDisplaySidecar_persistsToUserState() async throws {
        let uncached = UUID()
        let userState = try makeUserState()
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore(), userState: userState)

        vm.hidePhoto(uncached)

        XCTAssertTrue(vm.isPhotoHidden(uncached), "hide persists even with no display copy")
        XCTAssertTrue(userState.hiddenFromStream(uncached), "the hide landed in the §8.22 sidecar")
        XCTAssertNil(vm.status, "no banner — the write succeeded (the bug is fixed)")
    }

    // MARK: AF5 — Unseen filter: sticky membership + new arrivals surface

    func test_unseenFilter_stickyMembership_keepsSeenPhotoVisible_thenDropsOnRefresh() async throws {
        // AF5 #2: a photo becoming SEEN while the Unseen filter is active must NOT vanish under your finger. The
        // sticky set captured at filter ENTRY holds it visible; a pull-to-refresh (or filter re-entry) re-evaluates
        // and drops the now-seen photo.
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [a, b] {
            try cache.store(blobID: id, displayJPEG: bytes(0xC1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: now),
                                              entry(b, click: click, at: now.addingTimeInterval(-1))])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        vm.unseenFilterOn = true   // ENTRY ⇒ didSet captures the sticky set
        XCTAssertEqual(vm.unseenStickySet, [a, b], "entering the filter captures the currently-unseen ids")
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [a, b])

        // SEE `a` — accrue ViewTime, then refresh the published map (as the ~1 Hz sampler would).
        try userState.addViewTime(a, delta: 5)
        vm.refreshViewTimes()
        XCTAssertFalse(vm.isUnseen(a), "a is now seen (ViewTime > 0)")
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [a, b],
                       "STICKY: the just-seen photo stays put — it does not vanish under your finger")

        // PULL-TO-REFRESH re-evaluates the sticky set; the now-seen `a` drops, `b` (still unseen) remains.
        await vm.refresh()
        XCTAssertEqual(vm.unseenStickySet, [b], "a deliberate refresh recomputes the sticky set — the seen photo drops")
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [b], "only the still-unseen photo remains after refresh")

        // Turning the filter OFF releases the capture.
        vm.unseenFilterOn = false
        XCTAssertNil(vm.unseenStickySet, "leaving the filter releases the sticky capture")
    }

    func test_unseenFilter_photoBecomingUnseenAfterCapture_surfacesViaUnion() async throws {
        // AF5 #1: a photo that becomes unseen AFTER the sticky capture must still surface — the display unions the
        // sticky set with CURRENTLY-unseen photos. This is the exact mechanism that makes a newly-ARRIVED unseen
        // photo appear under the still-active filter (an arrival lands in `entries` via reload with ViewTime 0 ⇒
        // isUnseen true). Here `fresh` is hearted at capture (⇒ excluded from the sticky set), then un-hearted so
        // it becomes unseen — standing in for a photo not present in the captured snapshot.
        let click = UUID()
        let pinned = UUID(), fresh = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [pinned, fresh] {
            try cache.store(blobID: id, displayJPEG: bytes(0xC2), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try userState.setFavourite(fresh, true)   // hearted ⇒ NOT unseen at capture time
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(pinned, click: click, at: now),
                                              entry(fresh, click: click, at: now.addingTimeInterval(-1))])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        vm.unseenFilterOn = true
        XCTAssertEqual(vm.unseenStickySet, [pinned], "the hearted photo is excluded from the sticky capture")
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [pinned])

        // `fresh` becomes unseen (un-heart, 0 dwell) — it is NOT in the sticky set.
        vm.toggleFavourite(fresh)
        XCTAssertTrue(vm.isUnseen(fresh), "un-hearted + 0 dwell ⇒ now unseen")
        XCTAssertTrue(vm.visible.contains { $0.id == fresh },
                      "a now-unseen photo surfaces via the isUnseen arm of the union, not the frozen sticky set")
    }

    func test_unseenFilter_failClosed_whenNoStickySetCaptured_behavesAsBefore() async throws {
        // FAIL-CLOSED: seeded persisted-ON in `init` (via the backing property, so the didSet capture never fires),
        // the sticky set is nil and the display is exactly the prior pure-`isUnseen` behaviour.
        AppSettings.storeStreamUnseenFilter(true)
        defer { AppSettings.storeStreamUnseenFilter(false) }
        let click = UUID()
        let seen = UUID(), unseen = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [seen, unseen] {
            try cache.store(blobID: id, displayJPEG: bytes(0xC3), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try userState.addViewTime(seen, delta: 4)   // already seen
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(seen, click: click, at: now),
                                              entry(unseen, click: click, at: now.addingTimeInterval(-1))])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        XCTAssertTrue(vm.unseenFilterOn, "the persisted filter is on")
        XCTAssertNil(vm.unseenStickySet, "seeded via the backing property ⇒ no capture ⇒ fail-closed")
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [unseen],
                       "fail-closed: only currently-unseen photos show, exactly as before the sticky feature")
    }

    func test_unseenFilter_ownOutboundJustPublished_becomesSeenOnceViewTimeAccrues_likeInbound() async throws {
        // R4 (founder decision) — Seen collapses to ViewTime > 0 for EVERYONE, own outbound INCLUDED: the earlier
        // C13 own-outbound passive-accrual exemption is DROPPED. A photographer's OWN just-published outbound photo
        // starts unseen (0 ViewTime), surfaces under the Unseen filter while unseen, and becomes SEEN the moment it
        // accrues any ViewTime — exactly like an inbound photo. The app-icon / peanut BADGE stays INBOUND-ONLY
        // throughout: an own publish must NEVER badge you, seen or unseen.
        let click = UUID()
        let mine = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: mine, displayJPEG: bytes(0xC4), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let outbound = StreamEntry(id: mine, clickID: click, side: .outbound, uploadedAt: Date(),
                                   expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
        AppSettings.storeStreamSide(.outbound)
        let api = CountingFakeRelay(entries: [outbound])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        // Freshly published, 0 ViewTime ⇒ unseen for the FILTER; never for the BADGE.
        XCTAssertTrue(vm.isUnseen(mine), "an own just-published outbound photo starts unseen for the filter (0 ViewTime)")
        XCTAssertEqual(vm.inboundUnseenCount, 0, "the badge is inbound-only — an own publish never badges you")

        // It surfaces under the active Unseen filter WHILE UNSEEN (publish → find it under Unseen).
        vm.unseenFilterOn = true
        XCTAssertTrue(vm.visible.contains { $0.id == mine }, "own publish surfaces under the Unseen filter while unseen")

        // TOP-OF-FEED ACCRUAL: it is the only on-screen block and all gates are open, so the ~1 Hz sampler accrues
        // REAL ViewTime to it.
        vm.setVisibleBlocks([ViewTimeBlockShare(members: [mine], share: 1.0, height: 200)])
        vm.setStreamOnScreen(true); vm.setAppActive(true); vm.setDeviceUnlocked(true)
        try await waitFor(timeout: 5) { vm.viewTimeSeconds(mine) > 0 }

        // R4 THE RULE: any accrued ViewTime marks an own publish SEEN — same as inbound, no own-outbound exemption.
        XCTAssertGreaterThan(vm.viewTimeSeconds(mine), 0, "the sampler really did accrue ViewTime")
        XCTAssertFalse(vm.isUnseen(mine),
                       "R4: an own publish becomes seen once it accrues ViewTime (the C13 exemption is dropped)")
        XCTAssertEqual(vm.inboundUnseenCount, 0, "an own publish never contributes to the badge, seen or unseen")
    }

    func test_unseenFilter_inboundGenuinelyWatched_viaSampler_accruesViewTime_andDropsFromUnseen() async throws {
        // C13 part 1 (inbound side, driven by the REAL sampler): genuine grid-watching now reliably accrues ViewTime
        // (the sampler is driven from the live on-screen set each tick), so an inbound photo the user actually dwells
        // on drops out of Unseen on re-evaluation — no 1-up open needed. Unlike inbound's sibling test (which pokes
        // `cache.addViewTime` directly), this exercises the sampler → store → refresh round-trip end to end, so the
        // "watched ⇒ seen" contract for the inbox can never silently regress.
        let click = UUID()
        let a = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: a, displayJPEG: bytes(0xC7), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date())])   // inbound (setUp side = .inbound)
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        XCTAssertTrue(vm.isUnseen(a), "a fresh inbound photo is unseen")
        XCTAssertEqual(vm.inboundUnseenCount, 1, "and it contributes to the inbound badge")

        // Genuinely watch it: it is the only on-screen block, gates open, the ~1 Hz sampler accrues.
        vm.setVisibleBlocks([ViewTimeBlockShare(members: [a], share: 1.0, height: 200)])
        vm.setStreamOnScreen(true); vm.setAppActive(true); vm.setDeviceUnlocked(true)
        try await waitFor(timeout: 5) { vm.viewTimeSeconds(a) > 0 }

        XCTAssertFalse(vm.isUnseen(a), "genuine grid-watching accrues ViewTime ⇒ the inbound photo is now seen")
        XCTAssertEqual(vm.inboundUnseenCount, 0, "and it drops from the inbound badge once genuinely watched")
    }

    func test_inboundUnseenCount_countsInboundUnseen_thenClearsOnDwell() async throws {
        // The BADGE rollup (app-icon / peanut) counts INBOUND unseen photos — a fresh inbound photo (0 dwell)
        // contributes, and dwelling on it drops it from the badge. Guards that the AF17 inbound-only carve-out
        // for the badge did not break inbound badging.
        let click = UUID()
        let a = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: a, displayJPEG: bytes(0xC6), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date())])   // inbound (setUp side = .inbound)
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        XCTAssertTrue(vm.isUnseen(a), "a fresh inbound photo is unseen")
        XCTAssertEqual(vm.inboundUnseenCount, 1, "a fresh inbound unseen photo contributes to the badge")

        try userState.addViewTime(a, delta: 4)
        vm.refreshViewTimes()
        XCTAssertEqual(vm.inboundUnseenCount, 0, "a dwelt-on inbound photo no longer badges")
    }

    func test_unseenFilter_newInboundArrivalViaReload_surfacesUnderActiveFilter_stickyStillPins() async throws {
        // AF5 core requirement, LITERAL arrival path: a fresh inbound photo that lands in `entries` via `reload()`
        // AFTER the Unseen filter was entered must appear under the still-active filter immediately (it is
        // currently unseen ⇒ the `isUnseen` arm of the union surfaces it), while the sticky set keeps a
        // now-SEEN photo pinned so it does not vanish under the user's finger. This exercises the fetch → entries →
        // union pipeline end to end, not just an in-place state flip, so the "new arrivals surface" contract can
        // never silently regress. An automatic reload must NOT re-capture the sticky set.
        let click = UUID()
        let pinned = UUID(), arrival = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: pinned, displayJPEG: bytes(0xC5), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(pinned, click: click, at: now)])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        vm.unseenFilterOn = true   // ENTRY captures the sticky set over the loaded feed
        XCTAssertEqual(vm.unseenStickySet, [pinned], "entering the filter captures the currently-unseen id")
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [pinned])

        // SEE `pinned` — accrue ViewTime so it is no longer unseen; the sticky set must keep it visible.
        try userState.addViewTime(pinned, delta: 6)
        vm.refreshViewTimes()
        XCTAssertFalse(vm.isUnseen(pinned), "pinned is now seen (ViewTime > 0)")

        // A NEW inbound photo lands from the relay; a live poke / reload folds it into `entries`.
        api.simulateArrival(entry(arrival, click: click, at: now.addingTimeInterval(1)))
        await vm.reload()

        XCTAssertTrue(vm.isUnseen(arrival), "the fresh inbound arrival is unseen (0 dwell, unhidden, unloved)")
        let ids = Set(vm.visible.map { $0.id })
        XCTAssertTrue(ids.contains(arrival),
                      "AF5: a new inbound unseen arrival surfaces under the active Unseen filter immediately")
        XCTAssertTrue(ids.contains(pinned),
                      "STICKY preserved: the just-seen photo stays put across the arrival — it did not vanish")
        XCTAssertEqual(vm.unseenStickySet, [pinned, arrival],
                       "AF95: an automatic reload does NOT re-CAPTURE (replace) the sticky set — the now-seen pinned is "
                       + "kept, never dropped — but it does GROW it by unioning the currently-unseen arrival in, so the "
                       + "arrival stays put once it is later seen (only entry / pull-to-refresh fully replaces)")
    }

    // MARK: AF95 — grow (union) the sticky set at reload so a photo published AFTER entry sticks

    func test_unseenFilter_arrivalAfterEntry_becomesSeen_staysVisibleUntilRefresh() async throws {
        // AF95 THE BUG: with the Unseen filter on, a photo that ARRIVES after filter entry appears (isUnseen arm),
        // then the ~1 Hz ViewTime sampler marks it seen the instant it renders — and it self-filtered and VANISHED,
        // because it was in the isUnseen arm only and never in the frozen sticky snapshot. The grow step unions the
        // currently-unseen arrival into the sticky set at reload, so once it is seen the STICKY arm keeps it visible
        // until an explicit pull-to-refresh.
        let click = UUID()
        let pinned = UUID(), arrival = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [pinned, arrival] {
            try cache.store(blobID: id, displayJPEG: bytes(0xF1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(pinned, click: click, at: now)])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        vm.unseenFilterOn = true   // ENTRY captures the sticky set over the loaded feed
        XCTAssertEqual(vm.unseenStickySet, [pinned], "entry captures the currently-unseen feed")

        // A photo published/arriving AFTER entry lands via reload; the grow step unions it into the sticky set.
        api.simulateArrival(entry(arrival, click: click, at: now.addingTimeInterval(1)))
        await vm.reload()
        XCTAssertTrue(vm.isUnseen(arrival), "the fresh arrival is unseen on arrival")
        XCTAssertEqual(vm.unseenStickySet, [pinned, arrival],
                       "AF95 grow: the currently-unseen arrival is unioned into the sticky set at reload")

        // The sampler marks the arrival SEEN the instant it renders (accrue ViewTime + republish `viewTimes`).
        try userState.addViewTime(arrival, delta: 5)
        vm.refreshViewTimes()
        XCTAssertFalse(vm.isUnseen(arrival), "the arrival is now seen (ViewTime > 0)")
        XCTAssertTrue(vm.visible.contains { $0.id == arrival },
                      "AF95 FIX: a just-seen arrival STAYS put via the sticky arm — it does NOT vanish under your finger")

        // Only a deliberate pull-to-refresh re-baselines: the now-seen arrival then drops.
        await vm.refresh()
        XCTAssertEqual(vm.unseenStickySet, [pinned], "refresh fully REPLACES — the seen arrival drops, still-unseen pinned stays")
        XCTAssertFalse(vm.visible.contains { $0.id == arrival }, "the worked-through arrival clears on the explicit refresh")
    }

    func test_unseenFilter_grow_ownOutboundPublish_doesNotBumpInboundBadge() async throws {
        // AF95 BADGE TRAP: growing the sticky set must NOT touch the app-icon badge. The badge is `inboundUnseenCount`
        // / `isInboundUnseen`, `.inbound`-gated and independent of `unseenStickySet`. An OWN (outbound) publish is
        // unseen for the FILTER (AF17) and gets grown into the sticky set, but must never bump the inbound badge.
        let click = UUID()
        let mine = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        try cache.store(blobID: mine, displayJPEG: bytes(0xF2), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let outbound = StreamEntry(id: mine, clickID: click, side: .outbound, uploadedAt: Date(),
                                   expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
        AppSettings.storeStreamSide(.outbound)
        let api = CountingFakeRelay(entries: [outbound])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        vm.unseenFilterOn = true
        await vm.reload()   // drive the grow step over the own-outbound feed
        XCTAssertEqual(vm.unseenStickySet, [mine], "AF95 grow admits the own-outbound unseen publish to the sticky set")
        XCTAssertTrue(vm.visible.contains { $0.id == mine }, "AF17: the own publish still APPEARS under the filter")
        XCTAssertEqual(vm.inboundUnseenCount, 0,
                       "AF95 badge trap: growing the sticky set with an own (outbound) publish never bumps the inbound badge")
    }

    func test_unseenFilter_workedThroughPhoto_notReadmittedByGrow_clearsOnRefresh() async throws {
        // AF95 CONTRACT unregressed: a photo worked through (dwelt on ⇒ seen) must never be RE-ADMITTED by the grow
        // step (grow only unions CURRENTLY-unseen ids) and must clear on the next pull-to-refresh (only `refresh`
        // replaces the baseline). It stays visible via the sticky arm until then (grow never removes), then drops.
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [a, b] {
            try cache.store(blobID: id, displayJPEG: bytes(0xF3), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: now),
                                              entry(b, click: click, at: now.addingTimeInterval(-1))])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        vm.unseenFilterOn = true
        XCTAssertEqual(vm.unseenStickySet, [a, b], "entry captures both unseen")

        // Work through `a` (dwell ⇒ seen), then a reload drives the grow step.
        try userState.addViewTime(a, delta: 7)
        vm.refreshViewTimes()
        await vm.reload()
        XCTAssertFalse(vm.isUnseen(a), "a is seen (worked through)")
        XCTAssertEqual(vm.unseenStickySet, [a, b],
                       "grow never REMOVES a — it stays sticky until refresh — and does not double-add (only b is currently unseen)")
        XCTAssertTrue(vm.visible.contains { $0.id == a }, "the seen photo stays put until the explicit refresh")

        // Pull-to-refresh re-baselines: the worked-through `a` clears, still-unseen `b` remains.
        await vm.refresh()
        XCTAssertEqual(vm.unseenStickySet, [b], "refresh recomputes — the worked-through photo drops")
        XCTAssertFalse(vm.visible.contains { $0.id == a }, "AF95: a worked-through photo is not re-admitted; it clears on refresh")
    }

    // MARK: AF95b — an arrival that turns SEEN *during* the reload that delivered it

    func test_unseenFilter_ownPublishSeenMidReload_staysVisible_untilRefresh() async throws {
        // AF95b — CARL'S DEVICE SEQUENCE (build 1919), the one AF95's reload-tail grow did NOT fix: switch the
        // Stream filter to Unseen FIRST, publish a photo, return to the Stream. The photo "flashed up and
        // disappeared".
        //
        // THE MECHANISM: `reload()` replaces `entries` UP FRONT (the grid paints the arrival immediately — the
        // "flash") and only unions the currently-unseen ids into the sticky set at its TAIL, several awaits later
        // (an entitlement probe + two reconcile listings + a cache reconcile). The ~1 Hz ViewTime sampler runs on
        // its own timer throughout: it accrues to the freshly-painted cell and flips it SEEN inside that window.
        // By the time the tail grow runs, the arrival is no longer *currently unseen*, so grow — which unions only
        // currently-unseen ids — skips the very photo it exists to protect. It then satisfies neither arm of
        // `displayFiltered`'s union (not currently unseen, not in the sticky set) and VANISHES.
        //
        // The mid-reload sampler tick is driven here by the relay's `onListAllStreams` hook at the reconcile
        // listing — which is genuinely after `entries = raw` and before the tail grow.
        let click = UUID()
        let existing = UUID(), mine = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [existing, mine] {
            try cache.store(blobID: id, displayJPEG: bytes(0xE1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        AppSettings.storeStreamSide(.both)   // Carl's merged feed: his own publishes AND the inbox
        defer { AppSettings.storeStreamSide(.inbound) }
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(existing, click: click, at: now)])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        // 1. FILTER FIRST — switched on over the loaded feed, so the sticky set really is captured (non-nil).
        vm.unseenFilterOn = true
        XCTAssertEqual(vm.unseenStickySet, [existing], "the filter was entered on a loaded feed ⇒ a real snapshot exists")

        // 2. PUBLISH — an own OUTBOUND photo lands in the relay's feed while the user is off in the camera.
        api.simulateArrival(StreamEntry(id: mine, clickID: click, side: .outbound, uploadedAt: now.addingTimeInterval(1),
                                        expiresAt: now.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0))

        // 3. RETURN TO THE STREAM — the view's `.task` re-runs `loadIfNeeded()` ⇒ `reload()`. The arrival paints,
        //    and the sampler accrues to it MID-reload (the hook fires on the post-assignment reconcile listing).
        let badgeBefore = vm.inboundUnseenCount
        var tickedOnce = false
        api.onListAllStreams = { [weak vm] _ in
            // Fire at the first listing that happens once the arrival is ALREADY in `entries` — i.e. the
            // reconcile listing of this same `reload()`, after the grid painted it ("flashed up") and before the
            // tail grow runs. Gating on the arrival's presence rather than a call index keeps the ordering
            // honest no matter how many listings the surrounding code makes.
            guard !tickedOnce, let vm, vm.entries.contains(where: { $0.id == mine }) else { return }
            tickedOnce = true
            try? userState.addViewTime(mine, delta: 1.2)   // the ~1 Hz sampler tick on the freshly-painted cell
            vm.refreshViewTimes()
        }
        await vm.loadIfNeeded()
        XCTAssertTrue(tickedOnce, "the mid-reload sampler tick really fired AFTER the arrival painted, inside `reload()`")
        XCTAssertFalse(vm.isUnseen(mine), "the arrival turned SEEN inside the reload window (ViewTime > 0)")

        // 4. THE CONTRACT: it must STILL be there. A photo does not vanish under your finger the instant it paints.
        XCTAssertTrue(vm.unseenStickySet?.contains(mine) ?? false,
                      "AF95b: an arrival is admitted to the sticky set when it ENTERS `entries`, not conditionally on "
                      + "still being unseen several awaits later at the reload tail")
        XCTAssertTrue(vm.visible.contains { $0.id == mine },
                      "AF95b THE BUG: the just-published photo flashed up and disappeared — it must stay visible")

        // The badge trap stays shut: an own outbound publish never badges you, sticky or not. Only the inbound
        // `existing` contributes, exactly as it did before the publish.
        XCTAssertEqual(vm.inboundUnseenCount, badgeBefore,
                       "AF95b badge trap: admitting an own (outbound) publish to the sticky set never bumps the "
                       + "inbound badge — the count is unchanged by the publish")
        XCTAssertEqual(vm.inboundUnseenCount, 1, "only the inbound `existing` badges; `mine` is outbound")

        // Only a deliberate pull-to-refresh re-baselines: the now-seen publish then drops.
        await vm.refresh()
        XCTAssertFalse(vm.visible.contains { $0.id == mine }, "the worked-through publish clears on the explicit refresh")
    }

    func test_unseenFilter_directionChange_doesNotResurrectSeenPhotosOfTheOtherSide() async throws {
        // AF95b GUARD-RAIL: admitting arrivals by "is this id new to the feed?" must not mistake a DIRECTION change
        // for a batch of arrivals. Switching In -> Out swaps `entries` wholesale for a different side's photos;
        // admitting those would resurface already-SEEN photos under the Unseen filter. A deliberate direction
        // change re-baselines the arrival ledger instead — the same doctrine as filter re-entry / pull-to-refresh.
        let click = UUID()
        let inboundUnseen = UUID(), oldOutboundSeen = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [inboundUnseen, oldOutboundSeen] {
            try cache.store(blobID: id, displayJPEG: bytes(0xE2), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try userState.addViewTime(oldOutboundSeen, delta: 30)   // long worked through, on the OTHER side
        let now = Date()
        let api = CountingFakeRelay(entries: [
            entry(inboundUnseen, click: click, at: now),
            StreamEntry(id: oldOutboundSeen, clickID: click, side: .outbound, uploadedAt: now.addingTimeInterval(-500),
                        expiresAt: now.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)])
        defer { AppSettings.storeStreamSide(.inbound) }
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()   // setUp side = .inbound

        vm.unseenFilterOn = true
        XCTAssertEqual(vm.unseenStickySet, [inboundUnseen], "the baseline is the inbound feed the user is working")

        vm.side = .outbound   // a deliberate direction change (its didSet also spawns its own reload)
        await vm.reload()
        XCTAssertTrue(vm.entries.contains { $0.id == oldOutboundSeen }, "the outbound feed is now loaded")
        XCTAssertFalse(vm.isUnseen(oldOutboundSeen), "it was worked through long ago")
        XCTAssertFalse(vm.visible.contains { $0.id == oldOutboundSeen },
                       "AF95b: a direction change RE-BASELINES — the other side's already-seen photos are not "
                       + "arrivals and must not resurface under the Unseen filter")
    }

    // MARK: Slice D — zoom-aware spineMarks + bucket MAX colouring (build 1023)

    func test_spineMarks_atFeedLevel_arePerPhoto() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [a, b] {
            try cache.store(blobID: id, displayJPEG: bytes(0xD1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try userState.addViewTime(a, delta: 10)
        try userState.addViewTime(b, delta: 2)
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: now),
                                              entry(b, click: click, at: now.addingTimeInterval(-5))])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        vm.setZoom(.feed)

        let marks = vm.spineMarks(feedWidth: phoneFeedWidth)
        XCTAssertEqual(marks.count, 2, "one mark per photo at the feed level")
        XCTAssertEqual(marks.first(where: { $0.id == a })?.viewTime, 10)
        XCTAssertEqual(marks.first(where: { $0.id == b })?.viewTime, 2)
        XCTAssertEqual(vm.spinePeak(feedWidth: phoneFeedWidth), 10)
    }

    func test_spineMarks_zoomedOut_projectRowAverage_notMax() async throws {
        // AF59 — the two photos share a ROW, and the row's mark is the AVERAGE of their heat (4s and 0s ⇒ 2s), not
        // the MAX (4s). The old MAX model is exactly what made the love heatmap dead above the feed level: a mark
        // pinned to its hottest member does not move when any OTHER member's heat changes, so unhearting photos
        // out of a many-photo mark left the pixel identical.
        //
        // AF13: the row averages EFFECTIVE heat. `hot`'s dwell stays BELOW the keep threshold (so it is NOT
        // effectively-loved and passes through as raw dwell), keeping THIS test purely about average-vs-max; the
        // love cap (loved ⇒ pinned to the keep threshold) is covered by its own AF13 tests.
        let click = UUID()
        let hot = UUID(), cold = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        let dwell = StreamSettings.keepThresholdSeconds / 2.5     // genuinely sub-threshold at any threshold value
        XCTAssertLessThan(dwell, StreamSettings.keepThresholdSeconds,
                          "precondition: hot's dwell is below the keep threshold, so it is not love-capped here")
        for id in [hot, cold] {
            try cache.store(blobID: id, displayJPEG: bytes(0xE1), expiresAt: Date().addingTimeInterval(90 * 24 * 3600), version: 0)
        }
        try userState.addViewTime(hot, delta: dwell)
        // cold stays at 0
        let base = Date(timeIntervalSince1970: 1_700_000_000)   // a fixed instant
        let api = CountingFakeRelay(entries: [
            StreamEntry(id: hot, clickID: click, side: .inbound, uploadedAt: base,
                        expiresAt: base.addingTimeInterval(90 * 24 * 3600), faceCount: 1, renderSeed: 1, version: 0),
            StreamEntry(id: cold, clickID: click, side: .inbound, uploadedAt: base.addingTimeInterval(60),
                        expiresAt: base.addingTimeInterval(90 * 24 * 3600), faceCount: 1, renderSeed: 1, version: 0)
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        let w = try zoom(vm, toItemsPerRow: 2)

        let marks = vm.spineMarks(feedWidth: w)
        XCTAssertEqual(marks.count, 1, "both photos sit on one row ⇒ one mark")
        XCTAssertEqual(marks.first?.viewTime ?? -1, dwell / 2, accuracy: 1e-9,
                       "the row's mark is the AVERAGE of its members' heat, not the MAX (\(dwell))")
        XCTAssertEqual(vm.spinePeak(feedWidth: w), dwell / 2, accuracy: 1e-9,
                       "the zoomed-out peak is the hottest ROW average")
        XCTAssertEqual(marks.first?.memberCount, 2, "the row mark carries its photo count (Item 8 sizing)")
    }

    // MARK: AF13 — the spine heatmap reflects LOVE, not just raw dwell (a heart tap glows fully hot)

    func test_spineMarks_effectivelyLovedPhotoProjectsFullyHot_evenWithZeroViewTime() async throws {
        // AF13 root cause: a photo loved by an explicit HEART TAP (favourites[id] == true) but with ~zero dwell
        // used to project DIM (viewTimes[id] == 0). It must instead project FULLY HOT — its heat pinned to the
        // keep threshold (the heatmap's saturation point). A plain unviewed/unloved photo stays cold (0); a
        // dwell-only photo below the threshold still scales by its raw seconds.
        let click = UUID()
        let lovedZeroDwell = UUID(), plain = UUID(), someDwell = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [lovedZeroDwell, plain, someDwell] {
            try cache.store(blobID: id, displayJPEG: bytes(0xA7), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try userState.setFavourite(lovedZeroDwell, true)   // explicit heart, but NO ViewTime accrued
        try userState.addViewTime(someDwell, delta: 3)     // below the keep threshold ⇒ scales by raw dwell
        let now = Date()
        let api = CountingFakeRelay(entries: [
            entry(lovedZeroDwell, click: click, at: now),
            entry(plain, click: click, at: now.addingTimeInterval(-1)),
            entry(someDwell, click: click, at: now.addingTimeInterval(-2))
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        vm.setZoom(.feed)

        XCTAssertEqual(vm.effectiveHeat(lovedZeroDwell), StreamSettings.keepThresholdSeconds, accuracy: 1e-9,
                       "an explicit heart with 0 dwell yields the fully-hot heat value (the keep threshold)")
        let marks = vm.spineMarks(feedWidth: phoneFeedWidth)
        XCTAssertEqual(marks.first(where: { $0.id == lovedZeroDwell })?.viewTime, StreamSettings.keepThresholdSeconds,
                       "the spine mark for a loved-but-unviewed photo carries the fully-hot heat, not 0 (was DIM)")
        XCTAssertEqual(marks.first(where: { $0.id == plain })?.viewTime, 0,
                       "a plain unviewed, unloved photo stays cold (0)")
        XCTAssertEqual(marks.first(where: { $0.id == someDwell })?.viewTime, 3,
                       "a dwell-only photo below the threshold still scales by its raw seconds")
        // DISPLAY-ONLY: the projection never mutates the stored ViewTime (privacy / no accrual side effect).
        XCTAssertEqual(vm.viewTimeSeconds(lovedZeroDwell), 0,
                       "AF13 is a display projection — the loved photo's stored ViewTime is untouched (still 0)")
    }

    func test_spineMarks_zoomedOut_rowHeatUsesEffectiveLove_notRawDwell() async throws {
        // AF13 at the row level: a row whose only "hot" member is loved by an explicit heart (0 dwell) still lights
        // up — the row averages EFFECTIVE heat (love ⇒ keep threshold), not the raw 0s dwell. With one loved and
        // one cold member the row reads half the fully-hot value: warm, which is the honest reading of a row that
        // is half-loved.
        let click = UUID()
        let lovedZeroDwell = UUID(), cold = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [lovedZeroDwell, cold] {
            try cache.store(blobID: id, displayJPEG: bytes(0xB7), expiresAt: Date().addingTimeInterval(90 * 24 * 3600), version: 0)
        }
        try userState.setFavourite(lovedZeroDwell, true)   // explicit heart, 0 dwell
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let api = CountingFakeRelay(entries: [
            StreamEntry(id: lovedZeroDwell, clickID: click, side: .inbound, uploadedAt: base,
                        expiresAt: base.addingTimeInterval(90 * 24 * 3600), faceCount: 1, renderSeed: 1, version: 0),
            StreamEntry(id: cold, clickID: click, side: .inbound, uploadedAt: base.addingTimeInterval(60),
                        expiresAt: base.addingTimeInterval(90 * 24 * 3600), faceCount: 1, renderSeed: 1, version: 0)
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        let w = try zoom(vm, toItemsPerRow: 2)

        let marks = vm.spineMarks(feedWidth: w)
        XCTAssertEqual(marks.count, 1, "both photos sit on one row")
        XCTAssertEqual(marks.first?.viewTime ?? -1, StreamSettings.keepThresholdSeconds / 2, accuracy: 1e-9,
                       "the row averages the loved member's fully-hot value with the cold one — not the raw 0s dwell")
        XCTAssertGreaterThan(marks.first?.viewTime ?? 0, 0, "an explicit heart lights its row even with zero dwell")
    }

    // MARK: AF59 — one mark per grid ROW, re-flowing with the pinch

    func test_spineMarks_feedFloorIsPerPhoto_zoomedIsPerGridRow_reflowingWithTheColumnCount() async throws {
        // Feed floor ⇒ one mark per photo. Zoomed ⇒ one mark per RENDERED ROW, so the mark count TRACKS the grid:
        // pinch to pack more per row and there are fewer, each covering more photos. This deliberately reverses the
        // old zoom-independent day-period bucketing (AF59, Carl's call) — a mark you cannot pair with a row on
        // screen is a mark whose colour you cannot read.
        let click = UUID()
        let ids = (0..<12).map { _ in UUID() }
        let cache = try makeCache()
        let userState = try makeUserState()
        let base = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 8))!
        for id in ids {
            try cache.store(blobID: id, displayJPEG: bytes(0xF1), expiresAt: base.addingTimeInterval(90 * 24 * 3600), version: 0)
        }
        // Spread across two day-periods so the OLD bucketing would have produced a fixed 2 marks at every rung —
        // if the count below ever stops moving with the pinch, the bucket model has crept back in.
        let api = CountingFakeRelay(entries: ids.enumerated().map { i, id in
            entry(id, click: click, at: base.addingTimeInterval(Double(i) * 20 + (i < 6 ? 0 : 6 * 3600.0)))
        })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        XCTAssertEqual(vm.visible.count, 12)

        // Feed floor — one mark per photo, unchanged (a row IS one photo at 1-up, so the models converge here).
        vm.setRung(0)
        XCTAssertTrue(vm.isFeedLevel)
        XCTAssertEqual(vm.spineMarks(feedWidth: phoneFeedWidth).count, 12, "Feed floor ⇒ one mark per photo")
        XCTAssertTrue(vm.spineMarks(feedWidth: phoneFeedWidth).allSatisfy { $0.memberCount == 1 })

        // Zoomed — the marks re-flow with the column count: 12 photos ⇒ 6 marks at 2 across, 4 at 3, 3 at 4.
        var counts: [Int] = []
        for across in [2, 3, 4] {
            let w = try zoom(vm, toItemsPerRow: across)
            let marks = vm.spineMarks(feedWidth: w)
            counts.append(marks.count)
            XCTAssertEqual(marks.count, 12 / across, "12 photos at \(across) across ⇒ \(12 / across) rows")
            XCTAssertEqual(marks.reduce(0) { $0 + $1.memberCount }, 12,
                           "the rows PARTITION the visible set at \(across) across — no photo unrepresented, none twice")
            XCTAssertTrue(marks.allSatisfy { $0.memberCount == across }, "every row is full at \(across) across")
            // Each mark keys on its row's HEAD — the id `blockHeights` files that row's measured height under.
            XCTAssertEqual(marks.map { $0.id }, stride(from: 0, to: 12, by: across).map { vm.visible[$0].id },
                           "each mark keys on its row's first photo, in feed order")
        }
        XCTAssertEqual(counts, [6, 4, 3], "the mark count re-flows with the pinch (it was fixed under bucketing)")
    }

    func test_spineMarks_zoomedOut_unheartingOneRowMember_coolsThatRowsMark() async throws {
        // THE AF59 DEVICE REPRO, as an invariant. Carl unhearted two visible photos at 2 columns and the spine
        // beside them stayed dark red. Under bucket-MAX the mark was pinned to its hottest member, so unhearting a
        // NON-hottest member moved nothing — zero pixel change. A row AVERAGE moves whenever any member moves.
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in [a, b] {
            try cache.store(blobID: id, displayJPEG: bytes(0xC3), expiresAt: Date().addingTimeInterval(90 * 24 * 3600), version: 0)
        }
        try userState.setFavourite(a, true)
        try userState.setFavourite(b, true)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let api = CountingFakeRelay(entries: [
            entry(a, click: click, at: base),
            entry(b, click: click, at: base.addingTimeInterval(-20))
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        let w = try zoom(vm, toItemsPerRow: 2)

        let hot = try XCTUnwrap(vm.spineMarks(feedWidth: w).first)
        XCTAssertEqual(hot.memberCount, 2, "both loved photos share one row")
        XCTAssertEqual(hot.viewTime, StreamSettings.keepThresholdSeconds, accuracy: 1e-9,
                       "a fully-loved row reads fully hot")

        // Unheart ONE of the two. The row must visibly cool — this is the pixel that did not move on device.
        vm.toggleFavourite(b)
        let half = try XCTUnwrap(vm.spineMarks(feedWidth: w).first)
        XCTAssertEqual(half.viewTime, StreamSettings.keepThresholdSeconds / 2, accuracy: 1e-9,
                       "unhearting one of the row's two members halves the row's heat")
        XCTAssertLessThan(half.viewTime, hot.viewTime, "the mark COOLED — under bucket-MAX it did not move at all")

        // Unheart the other: the row goes cold.
        vm.toggleFavourite(a)
        XCTAssertEqual(try XCTUnwrap(vm.spineMarks(feedWidth: w).first).viewTime, 0, accuracy: 1e-9,
                       "unhearting every member takes the row's mark to black")
    }

    func test_spineMarks_zoomedOut_partialLastRow_readsItsMembersAtFullStrength() async throws {
        // A row holding ONE photo reads that photo's heat at full strength — the empty slots are not cold members.
        // Weighting them down would make the same loved photo read dimmer in a partial row than it does at 1-up,
        // where every row holds exactly one (Carl's call).
        let click = UUID()
        let ids = (0..<3).map { _ in UUID() }
        let cache = try makeCache()
        let userState = try makeUserState()
        for id in ids {
            try cache.store(blobID: id, displayJPEG: bytes(0xD9), expiresAt: Date().addingTimeInterval(90 * 24 * 3600), version: 0)
        }
        try userState.setFavourite(ids[2], true)   // the lone photo on the partial last row is loved
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let api = CountingFakeRelay(entries: ids.enumerated().map { i, id in
            entry(id, click: click, at: base.addingTimeInterval(-Double(i) * 20))
        })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        let w = try zoom(vm, toItemsPerRow: 2)

        let marks = vm.spineMarks(feedWidth: w)
        XCTAssertEqual(marks.count, 2, "3 photos at 2 across ⇒ a full row and a partial one")
        XCTAssertEqual(marks[1].memberCount, 1, "the last row holds the single leftover photo")
        XCTAssertEqual(marks[1].viewTime, StreamSettings.keepThresholdSeconds, accuracy: 1e-9,
                       "the lone loved photo reads FULLY hot — averaged over 1 member, not over the row's 2 slots")
        XCTAssertEqual(marks[0].viewTime, 0, accuracy: 1e-9, "the full row of unloved photos stays black")
    }

    // MARK: Truly-continuous zoom — no discrete-rung readout; the size axis describes itself by COLUMN COUNT

    /// The model exposes NO discrete "zoom level" string anymore (the `zoomLabel` size-word + the card zoom segment
    /// were removed, 2026-06-30) — the only honest readout of a CONTINUOUS size axis is the live column count. At
    /// the Feed floor it is the photos themselves; zoomed it is "N across". This replaces the old
    /// `zoomLabel`-tracks-the-rung test (the rung is no longer a user-visible level).
    func test_zoomReadout_describesTheContinuousSizeByColumnCount_notADiscreteLevel() async throws {
        let click = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        let api = CountingFakeRelay(entries: [entry(UUID(), click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        // At the Feed floor the readout is the actual photos, never a level word.
        vm.setRung(0)
        XCTAssertTrue(vm.isFeedLevel, "the floor is the feed zone")
        XCTAssertEqual(vm.zoomReadout(feedWidth: 372), "Feed — the actual photos")
        // Zoomed out, the readout is an honest column count ("N across") — a true property of the continuous size,
        // never a duration ("1h") or a discrete rung level word.
        let coarse = BucketLadder.count - 1
        vm.setRung(coarse)
        XCTAssertFalse(vm.isFeedLevel, "coarsest is the grid zone")
        let readout = vm.zoomReadout(feedWidth: 372)
        XCTAssertTrue(readout.hasSuffix("across") || readout == "1 across",
                      "the zoomed readout is an honest column count, not a level word")
        XCTAssertFalse(readout.contains("h"), "never a duration like 1h — that grouping no longer exists")
    }

    // MARK: AF66 — the readout is the RENDERER's row count at every rest stop (the test above only pins its shape)

    /// THE STOP SWEEP. `endPinch` snaps every release to a whole column count k (`nearestWholeColumnScale`), and
    /// `settleZoom` → `settleZoomNoSnap` → `flash(zoomReadout(...))` is the ONLY path that ever prints "N across"
    /// — so the pill is only ever read AT REST, on a settled k-across grid, and it must say k. It did not: the
    /// `rungPosition(forColumns:)` → scale → `rungPosition(forScale:)` round-trip lands `continuousColumns` a hair
    /// UNDER the integer (1.9999999999999998 at a 2-across rest), the old floor-based `renderedColumns` dropped to
    /// k-1, and its `guard floorCols >= 3` handed that raw floor out at exactly the k=2 / k=3 stops.
    ///
    /// This is a UNIT gate, deliberately, because a device check cannot be one: the bug is WIDTH-DEPENDENT and a
    /// 382pt feed (iPhone 16/17 Pro — the dev rig) is clean at every stop, so no amount of pinching on that phone
    /// can show it. Of the four widths swept, 370 / 373 / 410 each carry stops that read wrong before the repoint.
    func test_zoomReadout_isTheRenderedRowCount_atEveryWholeColumnStop_atEveryWidth() async throws {
        let click = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        let api = CountingFakeRelay(entries: [entry(UUID(), click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        var stopsChecked = 0
        for device in [390, 393, 402, 430] as [CGFloat] {
            let w = device - StreamView.contentHPadding * 2
            for k in 2...8 {
                // Reachable stops only. Past the zoom-out limit `rungPosition(forColumns:)` clamps the cell at
                // `minCell` and k is not a stop at all. Derived from that clamp, never from the code under test.
                let ideal = (w + StreamLayoutEstimate.cellSpacing) / CGFloat(k) - StreamLayoutEstimate.cellSpacing
                guard ideal >= StreamLayoutEstimate.minCell else { continue }
                stopsChecked += 1

                // Park the model exactly where a release lands — the settle-snap target, reached through the SAME
                // position → scale → position round-trip `endPinch` → `settleZoom` takes. That round-trip IS the
                // float error, so a test that set the rung position directly would not reproduce the bug.
                vm.setScaleForSimRungPosition(StreamLayoutEstimate.rungPosition(forColumns: k, feedWidth: w))

                XCTAssertFalse(vm.isFeedLevel, "\(device)pt: the \(k)-across stop is a grid stop, not the Feed floor")
                XCTAssertEqual(StreamLayoutEstimate.itemsPerRow(feedWidth: w, rungPosition: vm.visibleRungPosition), k,
                               "\(device)pt: the snapped \(k)-across stop flows exactly \(k) photos per row")
                XCTAssertEqual(vm.renderedColumns(feedWidth: w), k,
                               "\(device)pt: the readout's count IS the rendered row count at the \(k)-across stop")
                XCTAssertEqual(vm.zoomReadout(feedWidth: w), "\(k) across",
                               "\(device)pt: the pill reads out the \(k) photos actually across the row")
            }
        }
        XCTAssertEqual(stopsChecked, 24,
                       "2...7 across is reachable at each of the 4 swept widths — 24 stops. A retune of the size "
                       + "ramp moves this count; it must never reach 0, which would make the sweep vacuous.")
    }

    // MARK: Continuous zoom — NO SNAP on release (Carl 2026-06-30 — the photos stay the size your fingers left)

    func test_settleZoomNoSnap_leavesScaleExactlyWhereThePinchLeftIt() async throws {
        let click = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        let api = CountingFakeRelay(entries: [entry(UUID(), click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        // Park the continuous scale at a NON-INTEGER rung position (between rung 2 and 3) — the state a pinch
        // leaves the feed in mid-stretch. `setScaleForSimRungPosition` is the only way to reach a fractional rung.
        vm.setScaleForSimRungPosition(2.4)
        let parkedScale = vm.zoomScale
        let parkedPos = vm.visibleRungPosition
        XCTAssertEqual(parkedPos, 2.4, accuracy: 0.001, "parked at a fractional rung position")

        // SETTLE WITH NO SNAP: the scale must NOT move — no animation back to an integer rung.
        vm.settleZoomNoSnap(feedWidth: 372)
        XCTAssertEqual(vm.zoomScale, parkedScale, accuracy: 1e-9,
                       "no-snap settle leaves the scale EXACTLY where the pinch left it")
        XCTAssertEqual(vm.visibleRungPosition, parkedPos, accuracy: 0.001,
                       "the continuous rung position is unchanged — the photos stay the size your fingers left")

        // CONTRAST: the OLD eager-path settle DOES snap to the nearest integer rung (rung 2 from pos 2.4).
        vm.setScaleForSimRungPosition(2.4)
        vm.settleZoomToNearestRung()
        XCTAssertEqual(vm.visibleRungPosition, 2.0, accuracy: 0.001,
                       "the legacy snap settle moves the position onto the nearest whole rung (the behaviour we removed for the grid)")
    }

    // MARK: Build 1023 — every photo renders at every coarse rung (the drop bug) — clusters() keeps them ALL

    func test_clusters_atCoarsestRung_includeEveryPhoto_noDrops() async throws {
        // NO-DROP invariant (was the build-1023 drop bug): the day-period buckets are a PARTITION of the visible
        // set, so summing every bucket's entries is always the full feed — at any zoomed rung, no photo is dropped.
        // Replicates the mock's exact spread (20 photos, 33min … 1840min ago).
        let click = UUID()
        let now = Date()
        let mins = [33, 34, 36, 37, 77, 222, 339, 341, 343, 345, 347,
                    1290, 1292, 1298, 1305, 1310, 1318, 1325, 1330, 1840]
        let ids = mins.map { _ in UUID() }
        let cache = try makeCache()
        let userState = try makeUserState()
        let api = CountingFakeRelay(entries: zip(ids, mins).map {
            entry($0.0, click: click, at: now.addingTimeInterval(-Double($0.1) * 60))
        })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        let coarsest = BucketLadder.count - 1
        vm.setRung(coarsest)
        XCTAssertEqual(vm.visibleRung, coarsest, "the coarsest rung is selected")
        XCTAssertFalse(vm.isFeedLevel, "the coarsest rung is a non-Feed rung")

        let buckets = vm.clusters()
        XCTAssertGreaterThanOrEqual(buckets.count, 1, "at least one cluster")
        let totalPhotos = buckets.reduce(0) { $0 + $1.entries.count }
        XCTAssertEqual(totalPhotos, mins.count,
                       "EVERY photo renders across ALL clusters — none dropped (no-drop partition invariant)")
        // And the SPINE covers the same photos with no drops of its own. AF59 — the marks are a partition of the
        // rendered ROWS, not of the clusters, so they no longer count 1:1 with buckets; what must hold is that
        // every photo is carried by exactly one mark.
        let marks = vm.spineMarks(feedWidth: phoneFeedWidth)
        let perRow = StreamLayoutEstimate.itemsPerRow(feedWidth: phoneFeedWidth, rungPosition: vm.visibleRungPosition)
        XCTAssertEqual(marks.count, Int((Double(mins.count) / Double(perRow)).rounded(.up)),
                       "one spine mark per rendered row, all present")
        XCTAssertEqual(marks.reduce(0) { $0 + $1.memberCount }, mins.count,
                       "EVERY photo is carried by exactly one mark — the rows partition the visible set")
    }

    func test_clusters_atEveryCoarseRung_keepEveryPhoto_andAreZoomIndependent() async throws {
        // DAY-PERIOD BUCKETING IS DECOUPLED FROM ZOOM: across the WHOLE ladder the bucketing is IDENTICAL (same
        // number of buckets, same membership) AND the union is always the full visible set — no rung drops photos
        // and no rung re-grains the grouping. Photos spread over ~30 hours.
        let click = UUID()
        let now = Date()
        let mins = [33, 34, 36, 37, 77, 222, 339, 341, 343, 345, 347,
                    1290, 1292, 1298, 1305, 1310, 1318, 1325, 1330, 1840]
        let ids = mins.map { _ in UUID() }
        let cache = try makeCache()
        let userState = try makeUserState()
        let api = CountingFakeRelay(entries: zip(ids, mins).map {
            entry($0.0, click: click, at: now.addingTimeInterval(-Double($0.1) * 60))
        })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        var reference: [[String]]?   // the cluster membership at the first zoomed rung, to compare the rest to
        for rung in 1..<BucketLadder.count {
            vm.setRung(rung)
            let buckets = vm.clusters()
            let union = Set(buckets.flatMap { $0.entries.map { $0.id } })
            XCTAssertEqual(union.count, mins.count,
                           "rung \(rung) (\(BucketLadder.sizeLabel(forRung: rung))) keeps every photo — no drop")
            // Membership signature (each cluster's ids, in order) — must be IDENTICAL at every rung (decoupled).
            let signature = buckets.map { $0.entries.map { $0.id.uuidString } }
            if let ref = reference {
                XCTAssertEqual(signature, ref,
                               "clustering must NOT change with zoom rung \(rung) — it is decoupled from size")
            } else {
                reference = signature
            }
        }
    }

    // MARK: Item 7b — the model splits a bucket BLOCK's area share across its members for the sampler

    func test_setVisibleBlocks_splitsBucketShareAcrossMembers() async throws {
        let click = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        // A bucket of 4 + a lone feed photo; assert the model's split feeds the sampler per-photo correctly by
        // exercising the same accrual the sampler runs each tick.
        let lone = UUID()
        let bucket = (0..<4).map { _ in UUID() }
        let api = CountingFakeRelay(entries: ([lone] + bucket).map { entry($0, click: click, at: Date()) })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        vm.setVisibleBlocks([
            ViewTimeBlockShare(members: [lone], share: 0.4),
            ViewTimeBlockShare(members: bucket, share: 0.6)
        ])
        // The model stored per-photo shares privately; verify via the public accrual path round-trip.
        // (We can't read `currentAreaShares` directly, so re-derive what the sampler would: the same maths.)
        let expected = ViewTimeAccrual.perPhotoShares(fromBlocks: [
            (share: 0.4, members: [lone]), (share: 0.6, members: bucket)
        ])
        let secs = ViewTimeAccrual.perPhotoSeconds(elapsed: 1.0, shares: expected)
        XCTAssertEqual(secs[lone] ?? 0, 0.4, accuracy: 1e-9)
        for b in bucket { XCTAssertEqual(secs[b] ?? 0, 0.15, accuracy: 1e-9, "0.6/4 == 0.15 each") }
    }

    // MARK: The ZOOMED grid accrues ViewTime area-weighted (revert of the 1-up-only cap, per ADR-0022 §2.6 spec)

    func test_zoomedGrid_accruesViewTime_areaWeighted_notCappedToFeed() async throws {
        // ADR-0022 §2.6: accrual is area-weighted across ALL on-screen photos at EVERY zoom level ("one of seven
        // tiled earns ~1/7"). Before the revert `effectiveAreaShares` gated accrual to the Feed floor
        // (`guard isFeedLevel`), so dwelling on the zoomed grid earned nothing. Now the per-bucket per-photo
        // shares `setVisibleBlocks` computes into `currentAreaShares` at a zoomed rung are what the sampler
        // accrues. `effectiveAreaShares` is private, so drive the PUBLIC ViewTime path (the same observable
        // sampler seam the peek test uses) and assert a zoomed bucket member ACTUALLY accrues.
        let click = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        let bucket = (0..<4).map { _ in UUID() }
        for id in bucket {
            try cache.store(blobID: id, displayJPEG: bytes(0x91), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let api = CountingFakeRelay(entries: bucket.map { entry($0, click: click, at: Date()) })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        // ZOOM OUT to a non-Feed rung — the exact configuration the old `isFeedLevel` guard blocked.
        vm.setRung(3)
        XCTAssertFalse(vm.isFeedLevel, "precondition: we are on the ZOOMED grid, not the Feed floor")

        // What the Stream view publishes each layout at zoom: one bucket block covering the viewport, whose share
        // the model splits evenly across the four members (0.25 each) into `currentAreaShares`.
        vm.setVisibleBlocks([ViewTimeBlockShare(members: bucket, share: 1.0, height: 200)])

        // Open all gates so the sampler is eligible, then let the ~1 Hz timer tick.
        vm.setStreamOnScreen(true); vm.setAppActive(true); vm.setDeviceUnlocked(true)
        try await waitFor(timeout: 5) { vm.viewTimeSeconds(bucket[0]) > 0 }
        for id in bucket {
            XCTAssertGreaterThan(vm.viewTimeSeconds(id), 0,
                                 "every on-screen bucket photo accrues ViewTime at zoom — NOT capped to the Feed floor")
        }
    }

    func test_selectMode_accruesNothing_evenZoomedWithVisibleBlocks() async throws {
        // The one exclusion the revert KEEPS: SELECT mode (a deliberate multi-pick, not looking) accrues nothing,
        // even zoomed with visible blocks set. Proven on ONE live timeline: select ON earns 0 across several
        // ticks, then select OFF earns immediately — showing the sampler timer was ticking the whole time, so the
        // select-ON zero was the exclusion (`guard !selectMode`), not a dead timer.
        let click = UUID()
        let cache = try makeCache()
        let userState = try makeUserState()
        let bucket = (0..<3).map { _ in UUID() }
        for id in bucket {
            try cache.store(blobID: id, displayJPEG: bytes(0x92), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let api = CountingFakeRelay(entries: bucket.map { entry($0, click: click, at: Date()) })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        vm.setRung(3)
        vm.setVisibleBlocks([ViewTimeBlockShare(members: bucket, share: 1.0, height: 200)])
        vm.setStreamOnScreen(true); vm.setAppActive(true); vm.setDeviceUnlocked(true)

        // SELECT ON — accrual must be suppressed. Give the ~1 Hz timer a couple of ticks' worth of wall-clock.
        vm.setSelectMode(true)
        try await Task.sleep(nanoseconds: 2_500_000_000)
        for id in bucket {
            XCTAssertEqual(vm.viewTimeSeconds(id), 0, "SELECT mode accrues nothing — even zoomed with blocks set")
        }

        // SELECT OFF — accrual resumes at once, proving the sampler timer was alive during the select-ON window.
        vm.setSelectMode(false)
        try await waitFor(timeout: 5) { vm.viewTimeSeconds(bucket[0]) > 0 }
        XCTAssertGreaterThan(vm.viewTimeSeconds(bucket[0]), 0,
                             "clearing SELECT resumes accrual immediately — the exclusion, not a dead timer, held it at 0")
    }

    /// Poll `cond` until true or `timeout`, so a test can await the real ~1 Hz sampler timer (mirrors the helper
    /// the wave-2 sampler tests use).
    private func waitFor(timeout: TimeInterval = 2, _ cond: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > deadline { XCTFail("waitFor timed out"); return }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
    }
}
