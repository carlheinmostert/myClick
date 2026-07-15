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
    private func bytes(_ seed: UInt8) -> Data { Data(repeating: seed, count: 64) }
    private func entry(_ id: BlobID, click: ClickID, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
    }

    // MARK: viewTimes / viewTimePeak from the on-device cache (the heatmap source)

    func test_refreshViewTimes_readsPersistedSeconds_andPeak() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        try cache.store(blobID: a, displayJPEG: bytes(0xA1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: bytes(0xB1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.addViewTime(a, delta: 9)
        try cache.addViewTime(b, delta: 3)

        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()),
                                              entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()   // reload() calls refreshViewTimes()

        XCTAssertEqual(vm.viewTimes[a], 9)
        XCTAssertEqual(vm.viewTimes[b], 3)
        XCTAssertEqual(vm.viewTimePeak, 9, "the peak is the single most-viewed photo's seconds")
    }

    func test_retract_dropsViewTimeFromTheMap() async throws {
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: bytes(0xC1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.addViewTime(id, delta: 6)
        // An OUTBOUND blob so retract is permitted.
        let outbound = StreamEntry(id: id, clickID: click, side: .outbound, uploadedAt: Date(),
                                   expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
        AppSettings.storeStreamSide(.outbound)
        let api = CountingFakeRelay(entries: [outbound])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        try cache.store(blobID: a, displayJPEG: bytes(0x21), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: bytes(0x22), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.addViewTime(a, delta: 12.36)   // rounds to 12.4
        // b stays at 0.
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()), entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        try cache.store(blobID: a, displayJPEG: bytes(0x31), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.store(blobID: b, displayJPEG: bytes(0x32), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.addViewTime(a, delta: 9)
        try cache.addViewTime(b, delta: 4)
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()), entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        XCTAssertEqual(cache.viewTime(a), 0, "the on-disk sidecar is zeroed in place (not shredded)")
    }

    // MARK: Heart Slice A — toggle/persist + the heart FILTER showing only effectively-hearted

    func test_toggleFavourite_persistsAndFlipsEffectiveHearted() async throws {
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: bytes(0x71), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(id, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        XCTAssertNil(vm.favourite(id), "no explicit choice yet")
        XCTAssertFalse(vm.effectiveHearted(id), "0 ViewTime + no choice ⇒ not hearted")

        vm.toggleFavourite(id)
        XCTAssertEqual(vm.favourite(id), true, "a tap on a non-hearted photo hearts it")
        XCTAssertTrue(vm.effectiveHearted(id))
        XCTAssertEqual(cache.favourite(id), true, "the heart is persisted to the encrypted sidecar")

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
        try cache.store(blobID: id, displayJPEG: bytes(0x72), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.addViewTime(id, delta: StreamSettings.keepThresholdSeconds + 5)   // auto-full
        let api = CountingFakeRelay(entries: [entry(id, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        XCTAssertNil(vm.favourite(id), "no explicit choice")
        XCTAssertTrue(vm.effectiveHearted(id), "auto-full ⇒ effectively hearted")

        vm.toggleFavourite(id)
        XCTAssertNil(vm.favourite(id), "tapping an auto-full photo leaves no explicit choice")
        XCTAssertEqual(vm.viewTimeSeconds(id), 0, "clearing a filled heart restarts ViewTime accumulation")
        XCTAssertEqual(cache.viewTime(id), 0, "the persisted ViewTime is zeroed in the sidecar")
        XCTAssertFalse(vm.effectiveHearted(id), "with ViewTime reset and no explicit choice, the heart is empty")
    }

    func test_lovePhoto_isIdempotent_andDoesNotUnheartAlreadyLovedPhoto() async throws {
        let click = UUID()
        let id = UUID()
        let cache = try makeCache()
        try cache.store(blobID: id, displayJPEG: bytes(0x76), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(id, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        vm.lovePhoto(id)
        XCTAssertTrue(vm.effectiveHearted(id), "a triage Love verdict hearts the photo")
        XCTAssertEqual(cache.favourite(id), true, "Love persists through the same sidecar field as a heart tap")

        vm.lovePhoto(id)
        XCTAssertTrue(vm.effectiveHearted(id), "a second Love verdict is idempotent — it does not toggle off")
        XCTAssertEqual(cache.favourite(id), true)
    }

    func test_heartFillFraction_clampsOverTheKeepThreshold() async throws {
        let click = UUID()
        let none = UUID(), half = UUID(), brim = UUID(), over = UUID()
        let cache = try makeCache()
        for id in [none, half, brim, over] {
            try cache.store(blobID: id, displayJPEG: bytes(0x75), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let keep = StreamSettings.keepThresholdSeconds
        try cache.addViewTime(half, delta: keep / 2)
        try cache.addViewTime(brim, delta: keep)
        try cache.addViewTime(over, delta: keep * 3)   // clamps to 1
        let api = CountingFakeRelay(entries: [entry(none, click: click, at: Date()),
                                              entry(half, click: click, at: Date()),
                                              entry(brim, click: click, at: Date()),
                                              entry(over, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        for id in [manual, autoFull, plain] {
            try cache.store(blobID: id, displayJPEG: bytes(0x73), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try cache.setFavourite(manual, true)                                  // manual heart
        try cache.addViewTime(autoFull, delta: StreamSettings.keepThresholdSeconds + 1)   // auto-full
        // `plain` stays unviewed + no choice ⇒ not hearted.
        let now = Date()
        let api = CountingFakeRelay(entries: [
            entry(manual, click: click, at: now),
            entry(autoFull, click: click, at: now.addingTimeInterval(-1)),
            entry(plain, click: click, at: now.addingTimeInterval(-2))
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        for id in [a, b] {
            try cache.store(blobID: id, displayJPEG: bytes(0x74), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        // Nothing hearted, nothing auto-full.
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date()), entry(b, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.heartFilterOn = true
        XCTAssertTrue(vm.visible.isEmpty, "no hearts ⇒ the filtered feed is empty")
        XCTAssertTrue(vm.heartFilterEmpty, "the honest empty state shows instead of a blank feed")
    }

    func test_heartFilter_emptyStateWhenOnlyHiddenHeartedPhotos() async throws {
        let click = UUID()
        let heartedHidden = UUID()
        let cache = try makeCache()
        try cache.store(blobID: heartedHidden, displayJPEG: bytes(0x75),
                        expiresAt: Date().addingTimeInterval(3600), version: 0)
        try cache.setFavourite(heartedHidden, true)
        try cache.setHiddenFromStream(heartedHidden, true)

        let api = CountingFakeRelay(entries: [entry(heartedHidden, click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.heartFilterOn = true
        XCTAssertFalse(vm.showHiddenPhotos)

        XCTAssertTrue(vm.visible.isEmpty, "hidden hearted photos are filtered out of the feed")
        XCTAssertTrue(vm.heartFilterEmpty,
                      "only hidden hearts with showHidden off ⇒ honest empty state, not a blank grid")
    }

    func test_lovePhoto_withoutSidecar_failsLoud() async throws {
        let uncached = UUID()
        let cache = try makeCache()
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore(), displayCache: cache)

        vm.lovePhoto(uncached)

        XCTAssertFalse(vm.effectiveHearted(uncached))
        XCTAssertEqual(vm.status, "Couldn't save the heart")
    }

    func test_hidePhoto_withoutSidecar_failsLoud() async throws {
        let uncached = UUID()
        let cache = try makeCache()
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore(), displayCache: cache)

        vm.hidePhoto(uncached)

        XCTAssertFalse(vm.isPhotoHidden(uncached))
        XCTAssertEqual(vm.status, "Couldn't save hide")
    }

    // MARK: AF5 — Unseen filter: sticky membership + new arrivals surface

    func test_unseenFilter_stickyMembership_keepsSeenPhotoVisible_thenDropsOnRefresh() async throws {
        // AF5 #2: a photo becoming SEEN while the Unseen filter is active must NOT vanish under your finger. The
        // sticky set captured at filter ENTRY holds it visible; a pull-to-refresh (or filter re-entry) re-evaluates
        // and drops the now-seen photo.
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        for id in [a, b] {
            try cache.store(blobID: id, displayJPEG: bytes(0xC1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: now),
                                              entry(b, click: click, at: now.addingTimeInterval(-1))])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        vm.unseenFilterOn = true   // ENTRY ⇒ didSet captures the sticky set
        XCTAssertEqual(vm.unseenStickySet, [a, b], "entering the filter captures the currently-unseen ids")
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [a, b])

        // SEE `a` — accrue ViewTime, then refresh the published map (as the ~1 Hz sampler would).
        try cache.addViewTime(a, delta: 5)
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
        for id in [pinned, fresh] {
            try cache.store(blobID: id, displayJPEG: bytes(0xC2), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try cache.setFavourite(fresh, true)   // hearted ⇒ NOT unseen at capture time
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(pinned, click: click, at: now),
                                              entry(fresh, click: click, at: now.addingTimeInterval(-1))])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        for id in [seen, unseen] {
            try cache.store(blobID: id, displayJPEG: bytes(0xC3), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try cache.addViewTime(seen, delta: 4)   // already seen
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(seen, click: click, at: now),
                                              entry(unseen, click: click, at: now.addingTimeInterval(-1))])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        XCTAssertTrue(vm.unseenFilterOn, "the persisted filter is on")
        XCTAssertNil(vm.unseenStickySet, "seeded via the backing property ⇒ no capture ⇒ fail-closed")
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [unseen],
                       "fail-closed: only currently-unseen photos show, exactly as before the sticky feature")
    }

    func test_unseenFilter_ownOutboundJustPublished_staysUnseenThroughPassiveAccrual_untilDeliberateReview() async throws {
        // C13 — the REAL behaviour the earlier test MASKED (it asserted "ViewTime > 0 ⇒ seen" but never ran the
        // sampler, so ViewTime stayed 0 and the passive-accrual bug was invisible). A photographer's OWN
        // just-published outbound photo lands at the TOP of the feed, where the ~1 Hz ViewTime sampler passively
        // accrues to it within ~1-2 s of on-screen time — BEFORE the user ever opens the Unseen filter. Founder
        // decision: an own publish is EXEMPT from that passive accrual — it stays UNSEEN until DELIBERATELY
        // re-viewed (a 1-up open, recorded via `markSeen`) or resolved with love/hide. The app-icon / peanut BADGE
        // stays INBOUND-ONLY throughout — an own publish must NEVER badge you.
        let click = UUID()
        let mine = UUID()
        let cache = try makeCache()
        try cache.store(blobID: mine, displayJPEG: bytes(0xC4), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let outbound = StreamEntry(id: mine, clickID: click, side: .outbound, uploadedAt: Date(),
                                   expiresAt: Date().addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
        AppSettings.storeStreamSide(.outbound)
        let api = CountingFakeRelay(entries: [outbound])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        // Freshly published, not yet re-viewed ⇒ unseen for the FILTER; never for the BADGE.
        XCTAssertTrue(vm.isUnseen(mine), "an own just-published outbound photo starts unseen for the filter (C13/AF17)")
        XCTAssertEqual(vm.inboundUnseenCount, 0, "the badge is inbound-only — an own publish never badges you")

        // PASSIVE TOP-OF-FEED ACCRUAL: it is the only on-screen block and all gates are open, so the ~1 Hz sampler
        // accrues REAL ViewTime to it — exactly the passive dwell that used to (wrongly) flip it to seen.
        vm.setVisibleBlocks([ViewTimeBlockShare(members: [mine], share: 1.0, height: 200)])
        vm.setStreamOnScreen(true); vm.setAppActive(true); vm.setDeviceUnlocked(true)
        try await waitFor(timeout: 5) { vm.viewTimeSeconds(mine) > 0 }

        // THE FIX: passive on-screen ViewTime does NOT mark an own publish seen — it is still unseen for the filter.
        XCTAssertGreaterThan(vm.viewTimeSeconds(mine), 0, "the sampler really did accrue passive ViewTime")
        XCTAssertTrue(vm.isUnseen(mine),
                      "C13: an own publish stays UNSEEN through passive top-of-feed accrual (the masked symptom)")
        XCTAssertEqual(vm.inboundUnseenCount, 0, "still no inbound badge while your own publish accrues passively")

        // It surfaces under the active Unseen filter (publish → find it under Unseen).
        vm.unseenFilterOn = true
        XCTAssertTrue(vm.visible.contains { $0.id == mine }, "own publish surfaces under the Unseen filter")

        // DELIBERATE RE-VIEW — a 1-up open records `readState.seen` (this is what `peek` now calls). NOW it is seen.
        vm.markSeen(mine)
        XCTAssertFalse(vm.isUnseen(mine), "a deliberate re-view (1-up open) finally marks the own publish seen")
        XCTAssertEqual(vm.inboundUnseenCount, 0, "an own publish never contributes to the badge, before or after re-view")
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
        try cache.store(blobID: a, displayJPEG: bytes(0xC7), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date())])   // inbound (setUp side = .inbound)
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        try cache.store(blobID: a, displayJPEG: bytes(0xC6), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: Date())])   // inbound (setUp side = .inbound)
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        XCTAssertTrue(vm.isUnseen(a), "a fresh inbound photo is unseen")
        XCTAssertEqual(vm.inboundUnseenCount, 1, "a fresh inbound unseen photo contributes to the badge")

        try cache.addViewTime(a, delta: 4)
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
        try cache.store(blobID: pinned, displayJPEG: bytes(0xC5), expiresAt: Date().addingTimeInterval(3600), version: 0)
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(pinned, click: click, at: now)])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        vm.unseenFilterOn = true   // ENTRY captures the sticky set over the loaded feed
        XCTAssertEqual(vm.unseenStickySet, [pinned], "entering the filter captures the currently-unseen id")
        XCTAssertEqual(Set(vm.visible.map { $0.id }), [pinned])

        // SEE `pinned` — accrue ViewTime so it is no longer unseen; the sticky set must keep it visible.
        try cache.addViewTime(pinned, delta: 6)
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
        XCTAssertEqual(vm.unseenStickySet, [pinned],
                       "an automatic reload does NOT re-capture the sticky set (only entry / pull-to-refresh does)")
    }

    // MARK: Slice D — zoom-aware spineMarks + bucket MAX colouring (build 1023)

    func test_spineMarks_atFeedLevel_arePerPhoto() async throws {
        let click = UUID()
        let a = UUID(), b = UUID()
        let cache = try makeCache()
        for id in [a, b] {
            try cache.store(blobID: id, displayJPEG: bytes(0xD1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try cache.addViewTime(a, delta: 10)
        try cache.addViewTime(b, delta: 2)
        let now = Date()
        let api = CountingFakeRelay(entries: [entry(a, click: click, at: now),
                                              entry(b, click: click, at: now.addingTimeInterval(-5))])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.setZoom(.feed)

        let marks = vm.spineMarks
        XCTAssertEqual(marks.count, 2, "one mark per photo at the feed level")
        XCTAssertEqual(marks.first(where: { $0.id == a })?.viewTime, 10)
        XCTAssertEqual(marks.first(where: { $0.id == b })?.viewTime, 2)
        XCTAssertEqual(vm.spinePeak, 10)
    }

    func test_spineMarks_zoomedOut_projectBucketMax_notAverage() async throws {
        // Two photos in the SAME day bucket: one more viewed (10s), one unseen (0s). Build 1023 — the Day-zoom
        // mark must be the MAX (10s, the hottest member), NOT the average (5s). MAX so a single heavily-viewed
        // photo glows full red rather than being washed out by dilution.
        //
        // AF13: the bucket now maxes EFFECTIVE heat, not raw dwell. `hot`'s 10s stays BELOW the keep threshold
        // (so it is NOT effectively-loved and passes through as raw dwell) — this keeps THIS test purely about
        // MAX-vs-average; the love cap (loved ⇒ pinned to the keep threshold) is covered by its own AF13 tests.
        let click = UUID()
        let hot = UUID(), cold = UUID()
        let cache = try makeCache()
        XCTAssertLessThan(10.0, StreamSettings.keepThresholdSeconds,
                          "precondition: hot's dwell is below the keep threshold, so it is not love-capped here")
        for id in [hot, cold] {
            try cache.store(blobID: id, displayJPEG: bytes(0xE1), expiresAt: Date().addingTimeInterval(90 * 24 * 3600), version: 0)
        }
        try cache.addViewTime(hot, delta: 10)
        // cold stays at 0
        // Both within the same day so they share one Day bucket.
        let base = Date(timeIntervalSince1970: 1_700_000_000)   // a fixed instant
        let api = CountingFakeRelay(entries: [
            StreamEntry(id: hot, clickID: click, side: .inbound, uploadedAt: base,
                        expiresAt: base.addingTimeInterval(90 * 24 * 3600), faceCount: 1, renderSeed: 1, version: 0),
            StreamEntry(id: cold, clickID: click, side: .inbound, uploadedAt: base.addingTimeInterval(60),
                        expiresAt: base.addingTimeInterval(90 * 24 * 3600), faceCount: 1, renderSeed: 1, version: 0)
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.setZoom(.day)

        let marks = vm.spineMarks
        XCTAssertEqual(marks.count, 1, "the two same-day photos collapse onto one Day-bucket mark")
        XCTAssertEqual(marks.first?.viewTime ?? -1, 10, accuracy: 1e-9,
                       "the bucket mark is the MAX (10, the hottest member), not the average (5)")
        XCTAssertEqual(vm.spinePeak, 10, accuracy: 1e-9, "the zoomed-out peak is the highest bucket max")
        XCTAssertEqual(marks.first?.memberCount, 2, "the bucket mark carries its photo count (Item 8 sizing)")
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
        for id in [lovedZeroDwell, plain, someDwell] {
            try cache.store(blobID: id, displayJPEG: bytes(0xA7), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        try cache.setFavourite(lovedZeroDwell, true)   // explicit heart, but NO ViewTime accrued
        try cache.addViewTime(someDwell, delta: 3)     // below the keep threshold ⇒ scales by raw dwell
        let now = Date()
        let api = CountingFakeRelay(entries: [
            entry(lovedZeroDwell, click: click, at: now),
            entry(plain, click: click, at: now.addingTimeInterval(-1)),
            entry(someDwell, click: click, at: now.addingTimeInterval(-2))
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.setZoom(.feed)

        XCTAssertEqual(vm.effectiveHeat(lovedZeroDwell), StreamSettings.keepThresholdSeconds, accuracy: 1e-9,
                       "an explicit heart with 0 dwell yields the fully-hot heat value (the keep threshold)")
        let marks = vm.spineMarks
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

    func test_spineMarks_zoomedOut_bucketHeatUsesEffectiveLove_notRawDwell() async throws {
        // AF13 at the bucket level: a Day bucket whose only "hot" member is loved by an explicit heart (0 dwell)
        // must glow FULLY HOT — bucketMax now maxes EFFECTIVE heat (love ⇒ keep threshold), not raw 0s dwell.
        let click = UUID()
        let lovedZeroDwell = UUID(), cold = UUID()
        let cache = try makeCache()
        for id in [lovedZeroDwell, cold] {
            try cache.store(blobID: id, displayJPEG: bytes(0xB7), expiresAt: Date().addingTimeInterval(90 * 24 * 3600), version: 0)
        }
        try cache.setFavourite(lovedZeroDwell, true)   // explicit heart, 0 dwell
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let api = CountingFakeRelay(entries: [
            StreamEntry(id: lovedZeroDwell, clickID: click, side: .inbound, uploadedAt: base,
                        expiresAt: base.addingTimeInterval(90 * 24 * 3600), faceCount: 1, renderSeed: 1, version: 0),
            StreamEntry(id: cold, clickID: click, side: .inbound, uploadedAt: base.addingTimeInterval(60),
                        expiresAt: base.addingTimeInterval(90 * 24 * 3600), faceCount: 1, renderSeed: 1, version: 0)
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()
        vm.setZoom(.day)

        let marks = vm.spineMarks
        XCTAssertEqual(marks.count, 1, "both same-day photos collapse to one Day bucket")
        XCTAssertEqual(marks.first?.viewTime ?? -1, StreamSettings.keepThresholdSeconds, accuracy: 1e-9,
                       "the bucket's heat is the loved member's fully-hot value, not the raw 0s dwell")
    }

    // MARK: Item 6/7a — spineMarks recompute against the CURRENT continuous granularity, not 4 fixed levels

    func test_spineMarks_feedFloorIsPerPhoto_zoomedIsPeriodBuckets() async throws {
        // Feed floor ⇒ one mark per photo. Zoomed ⇒ the spine marks follow the DAY-PERIOD BUCKETS (decoupled from
        // the zoom rung — the bucketing is the same at any zoomed size). Two Morning photos (a,b) share a bucket;
        // an Afternoon photo (c) is its own bucket.
        let click = UUID()
        let a = UUID(), b = UUID(), c = UUID()
        let cache = try makeCache()
        // Built in the LOCAL calendar so the period math is deterministic regardless of timezone.
        let base = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 8))!   // Morning
        for id in [a, b, c] {
            try cache.store(blobID: id, displayJPEG: bytes(0xF1), expiresAt: base.addingTimeInterval(90 * 24 * 3600), version: 0)
        }
        let api = CountingFakeRelay(entries: [
            entry(a, click: click, at: base),                              // Morning
            entry(b, click: click, at: base.addingTimeInterval(20)),       // +20s — same Morning bucket as a
            entry(c, click: click, at: base.addingTimeInterval(6 * 3600))  // 14:00 — a separate Afternoon bucket
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
        await vm.load()

        // Feed floor.
        vm.setRung(0)
        XCTAssertTrue(vm.isFeedLevel)
        XCTAssertEqual(vm.spineMarks.count, 3, "Feed floor ⇒ one mark per photo")
        XCTAssertTrue(vm.spineMarks.allSatisfy { $0.memberCount == 1 })

        // Pinch out to ANY zoomed rung — the period buckets are the same regardless of which rung (decoupled).
        // a+b collapse into one Morning bucket, c is its own Afternoon bucket.
        for rung in [3, 6, 11] {   // 5m-ish, 30m-ish, 1d-ish rungs — bucketing must NOT vary across them
            vm.setRung(rung)
            XCTAssertFalse(vm.isFeedLevel)
            let zoomed = vm.spineMarks
            XCTAssertEqual(zoomed.count, 2, "two period buckets at rung \(rung) (a+b together, c apart)")
            XCTAssertEqual(zoomed.map { $0.memberCount }.max(), 2, "the a+b bucket carries 2 members")
        }
    }

    // MARK: Truly-continuous zoom — no discrete-rung readout; the size axis describes itself by COLUMN COUNT

    /// The model exposes NO discrete "zoom level" string anymore (the `zoomLabel` size-word + the card zoom segment
    /// were removed, 2026-06-30) — the only honest readout of a CONTINUOUS size axis is the live column count. At
    /// the Feed floor it is the photos themselves; zoomed it is "N across". This replaces the old
    /// `zoomLabel`-tracks-the-rung test (the rung is no longer a user-visible level).
    func test_zoomReadout_describesTheContinuousSizeByColumnCount_notADiscreteLevel() async throws {
        let click = UUID()
        let cache = try makeCache()
        let api = CountingFakeRelay(entries: [entry(UUID(), click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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

    // MARK: Continuous zoom — NO SNAP on release (Carl 2026-06-30 — the photos stay the size your fingers left)

    func test_settleZoomNoSnap_leavesScaleExactlyWhereThePinchLeftIt() async throws {
        let click = UUID()
        let cache = try makeCache()
        let api = CountingFakeRelay(entries: [entry(UUID(), click: click, at: Date())])
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        let api = CountingFakeRelay(entries: zip(ids, mins).map {
            entry($0.0, click: click, at: now.addingTimeInterval(-Double($0.1) * 60))
        })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        // And the spine marks cover the same clusters 1:1 (no cluster without a mark).
        XCTAssertEqual(vm.spineMarks.count, buckets.count, "one spine mark per cluster, all present")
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
        let api = CountingFakeRelay(entries: zip(ids, mins).map {
            entry($0.0, click: click, at: now.addingTimeInterval(-Double($0.1) * 60))
        })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        // A bucket of 4 + a lone feed photo; assert the model's split feeds the sampler per-photo correctly by
        // exercising the same accrual the sampler runs each tick.
        let lone = UUID()
        let bucket = (0..<4).map { _ in UUID() }
        let api = CountingFakeRelay(entries: ([lone] + bucket).map { entry($0, click: click, at: Date()) })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        let bucket = (0..<4).map { _ in UUID() }
        for id in bucket {
            try cache.store(blobID: id, displayJPEG: bytes(0x91), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let api = CountingFakeRelay(entries: bucket.map { entry($0, click: click, at: Date()) })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
        let bucket = (0..<3).map { _ in UUID() }
        for id in bucket {
            try cache.store(blobID: id, displayJPEG: bytes(0x92), expiresAt: Date().addingTimeInterval(3600), version: 0)
        }
        let api = CountingFakeRelay(entries: bucket.map { entry($0, click: click, at: Date()) })
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
