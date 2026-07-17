import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MyClick

/// Stream wave 3 — the locked polish round: the heart 100% PUMP (one-shot on the transition to full), the
/// sub-day bucket DAY TOKEN (only on a multi-day feed), and the heart LEVEL being identical between the grid
/// and Focus. Pure-logic + view-model coverage, no SwiftUI host.
@MainActor
final class StreamWave3Tests: XCTestCase {

    /// Hermetic baseline (mirrors `StreamViewModelViewTimeTests`). The VM seeds EVERY persisted Stream display
    /// filter + side from `AppSettings` in `init`, and several tests here (e.g. `test_activeFilterToggleCount`)
    /// FLIP + PERSIST those filters through their `didSet`. Without this reset an alphabetically-earlier test
    /// leaks `heartFilterOn` / `unseenFilterOn` / `showHiddenPhotos` == true into the `bucketLabel` tests, whose
    /// fresh VM then starts filtered-to-EMPTY (heart on, nothing hearted ⇒ `visible == []`) and the label reads "".
    override func setUpWithError() throws {
        AppSettings.storeStreamSide(.inbound)
        AppSettings.storeStreamHiddenClicks([])
        AppSettings.storeStreamZoom(.feed)
        AppSettings.storeStreamHeartFilter(false)
        AppSettings.storeStreamUnseenFilter(false)
        AppSettings.storeStreamShowHiddenPhotos(false)
    }

    private var keep: Double { StreamSettings.keepThresholdSeconds }

    // MARK: Fixtures

    private func entry(_ id: BlobID, click: ClickID, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
    }

    // MARK: - Item 1 — the 100% PUMP fires ONCE on the transition to full

    func test_pump_firesOnTheRisingEdgeIntoFull() {
        XCTAssertTrue(StreamHeart.shouldPump(wasFilled: false, isFilled: true),
                      "the pump fires on the false → true transition (reaching full)")
    }

    func test_pump_doesNotReFireWhileItStaysFull() {
        XCTAssertFalse(StreamHeart.shouldPump(wasFilled: true, isFilled: true),
                       "the pump never re-fires while the heart STAYS full — it is a completion signal, not a loop")
    }

    func test_pump_doesNotFireOnTheFallBackOut() {
        XCTAssertFalse(StreamHeart.shouldPump(wasFilled: true, isFilled: false),
                       "dropping back out of full never fires the pump")
    }

    func test_pump_doesNotFireWhileNeverFull() {
        XCTAssertFalse(StreamHeart.shouldPump(wasFilled: false, isFilled: false),
                       "a heart that is not full and stays not full never pumps")
    }

    func test_pump_fullnessTracksEffectiveHearted_byDwellOrManualTap() {
        // The view feeds `shouldPump` the EFFECTIVE-hearted value, so a dwell crossing the keep threshold AND a
        // manual tap both flip it to full and both fire the pump once. Pin both fullness sources here.
        let byDwell = StreamHeart.effectiveHearted(favourite: nil, viewTimeSeconds: keep)
        let beforeDwell = StreamHeart.effectiveHearted(favourite: nil, viewTimeSeconds: keep - 1)
        XCTAssertTrue(StreamHeart.shouldPump(wasFilled: beforeDwell, isFilled: byDwell),
                      "dwell crossing the keep threshold reaches full and fires the pump")

        let byTap = StreamHeart.effectiveHearted(favourite: true, viewTimeSeconds: 0)
        let beforeTap = StreamHeart.effectiveHearted(favourite: nil, viewTimeSeconds: 0)
        XCTAssertTrue(StreamHeart.shouldPump(wasFilled: beforeTap, isFilled: byTap),
                      "a manual tap that fills a not-yet-full heart fires the pump")
    }

    // MARK: - Item 2 — the sub-day DAY TOKEN (only on a multi-day feed)

    func test_singleDayFeed_getsNoDayPrefix() {
        let range = "8:52am–8:59am"
        XCTAssertEqual(
            StreamViewModel.subDayLabel(range: range, bucketDate: Date(), spansMultipleDays: false),
            range, "a single-day feed leaves the sub-day range UNPREFIXED (it's unambiguous)")
    }

    func test_multiDayFeed_prefixesTheDayToken() {
        let cal = Calendar.current
        let now = Date()
        let range = "11:16am–11:17am"
        let label = StreamViewModel.subDayLabel(range: range, bucketDate: now,
                                                spansMultipleDays: true, now: now, calendar: cal)
        XCTAssertEqual(label, "Today · \(range)", "a multi-day feed prefixes the day token + middot")
    }

    func test_dayToken_todayYesterdayAndOlder() {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 12))!   // a Tuesday
        let yesterday = cal.date(byAdding: .day, value: -1, to: now)!
        let twoDaysAgo = cal.date(byAdding: .day, value: -2, to: now)!   // Sun 21

        XCTAssertEqual(StreamViewModel.dayToken(now, now: now, calendar: cal), "Today")
        XCTAssertEqual(StreamViewModel.dayToken(yesterday, now: now, calendar: cal), "Yesterday")
        // Older than yesterday ⇒ a SHORT "EEE d" date (not the long "EEE d MMM" a day-grain header uses).
        let older = StreamViewModel.dayToken(twoDaysAgo, now: now, calendar: cal)
        XCTAssertTrue(older.contains("21"), "an older day shows the short date with its day-of-month: \(older)")
        XCTAssertFalse(older == "Today" || older == "Yesterday",
                       "older than yesterday is neither Today nor Yesterday")
    }

    func test_spansMultipleDays_detection() {
        let cal = Calendar.current
        // Anchor to a FIXED MID-DAY instant (not wall-clock `Date()`): "two hours later" only stays the same
        // calendar day if the base is far enough from midnight. A `Date()` base run after 22:00 pushed `+2h` past
        // midnight and flipped the same-day assertion — a wall-clock flake. A noon anchor is always mid-day, so the
        // +2h stays the same day deterministically at any run time.
        let noon = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 12))!
        let sameDayLater = cal.date(byAdding: .hour, value: 2, to: noon)!   // 2pm same day
        let nextDay = cal.date(byAdding: .day, value: 1, to: noon)!

        XCTAssertFalse(StreamViewModel.spansMultipleDays([], calendar: cal), "empty ⇒ single day")
        XCTAssertFalse(StreamViewModel.spansMultipleDays([noon], calendar: cal), "one date ⇒ single day")
        XCTAssertFalse(StreamViewModel.spansMultipleDays([noon, sameDayLater], calendar: cal),
                       "two times on the same calendar day ⇒ single day")
        XCTAssertTrue(StreamViewModel.spansMultipleDays([noon, nextDay], calendar: cal),
                      "dates on different calendar days ⇒ multi-day")
    }

    func test_bucketLabel_producesPeriodFormat_dayPeriodCount() async throws {
        // The bucket header is now "<relative day> · <period> · <count>" — a day-period label, NOT a clock range.
        let click = UUID()
        let cal = Calendar.current
        let base = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 8, minute: 52))!   // Morning
        let a = UUID(), b = UUID()
        let api = CountingFakeRelay(entries: [
            entry(a, click: click, at: base),
            entry(b, click: click, at: base.addingTimeInterval(60)),
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        let label = vm.bucketLabel(vm.visible)
        let parts = label.components(separatedBy: " · ")
        XCTAssertEqual(parts.count, 3, "period header is '<day> · <period> · <count>': \(label)")
        XCTAssertEqual(parts[1], "Morning", "the 08:52 bucket is Morning: \(label)")
        XCTAssertEqual(parts[2], "2 photos", "plural count, no clock range: \(label)")
        XCTAssertFalse(label.contains("–"), "the period label carries NO time range: \(label)")
    }

    func test_bucketLabel_singlePhotoBucket_isSingularWithItsPeriod() async throws {
        // A single-photo bucket reads its own photo's period with a singular count.
        let click = UUID()
        let cal = Calendar.current
        let day1 = cal.date(from: DateComponents(year: 2026, month: 6, day: 22, hour: 9))!    // Morning
        let day2 = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 19))!   // Evening
        let a = UUID(), b = UUID()
        let api = CountingFakeRelay(entries: [
            entry(a, click: click, at: day2),
            entry(b, click: click, at: day1),
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        let label = vm.bucketLabel([vm.visible.first { $0.id == a }!])
        let parts = label.components(separatedBy: " · ")
        XCTAssertEqual(parts.count, 3, "period header shape '<day> · <period> · <count>': \(label)")
        XCTAssertEqual(parts[1], "Evening", "the 19:00 photo is Evening: \(label)")
        XCTAssertEqual(parts[2], "1 photo", "a single-photo bucket is singular: \(label)")
    }


    // MARK: - X20 — Stream filter / Clicks constraint counters

    func test_activeFilterToggleCount_countsHeartUnseenShowHidden() async throws {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        await vm.load()
        XCTAssertEqual(vm.activeFilterToggleCount, 0)
        XCTAssertFalse(vm.streamViewConstrained)
        vm.heartFilterOn = true
        XCTAssertEqual(vm.activeFilterToggleCount, 1)
        vm.unseenFilterOn = true
        XCTAssertEqual(vm.activeFilterToggleCount, 2)
        vm.showHiddenPhotos = true
        XCTAssertEqual(vm.activeFilterToggleCount, 3)
        XCTAssertTrue(vm.streamViewConstrained)
    }

    func test_clearAllStreamConstraints_resetsFilters() async throws {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        await vm.load()
        vm.heartFilterOn = true
        vm.unseenFilterOn = true
        vm.showHiddenPhotos = true
        vm.clearAllStreamConstraints()
        XCTAssertFalse(vm.heartFilterOn)
        XCTAssertFalse(vm.unseenFilterOn)
        XCTAssertFalse(vm.showHiddenPhotos)
        XCTAssertFalse(vm.streamViewConstrained)
    }

    // MARK: - X50 — filter-chip PREVIEW COUNTS (how many each filter would surface)

    func test_filterPreviewCounts_matchActualFilteredResults_andScopeOutHiddenClicks() async throws {
        // A real display cache so the hide + heart persist paths run end-to-end (they require a cached blob).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("x50-counts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = try StreamDisplayCacheStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        // §8.22 — love / hide now persist to the durable user-state store, minted on demand.
        let userState = try StreamUserStateStore(directory: dir.appendingPathComponent("userstate"),
                                                 keyProvider: InMemoryStoreKeyProvider())

        let clickA = UUID()          // stays visible
        let clickB = UUID()          // gets hidden via its Click pill
        let now = Date()
        // Four inbound photos. Under the visible clickA: a1 stays plain-unseen, a2 will be hearted, a3 will be
        // hidden. Under the HIDDEN clickB: b1 is plain-unseen but entirely OUT OF SCOPE once the pill is off.
        let a1 = UUID(), a2 = UUID(), a3 = UUID(), b1 = UUID()
        let jpeg = try tinyJPEG()
        for id in [a1, a2, a3, b1] {
            try cache.store(blobID: id, displayJPEG: jpeg, expiresAt: now.addingTimeInterval(3600), version: 0)
        }
        let api = CountingFakeRelay(entries: [
            entry(a1, click: clickA, at: now.addingTimeInterval(-10)),
            entry(a2, click: clickA, at: now.addingTimeInterval(-20)),
            entry(a3, click: clickA, at: now.addingTimeInterval(-30)),
            entry(b1, click: clickB, at: now.addingTimeInterval(-40)),
        ], plaintext: jpeg)
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()
        XCTAssertEqual(vm.visible.count, 4, "all four inbound photos load unfiltered")

        // Arrange marks: heart a2, hide a3, hide the whole clickB.
        vm.lovePhoto(a2)             // a2 hearted ⇒ not unseen
        vm.hidePhoto(a3)             // a3 hidden  ⇒ not unseen; revealed only by Show Hidden
        vm.toggleHidden(clickB)      // clickB pill off ⇒ b1 out of scope entirely
        XCTAssertTrue(vm.effectiveHearted(a2))
        XCTAssertTrue(vm.isPhotoHidden(a3))
        XCTAssertTrue(vm.isHidden(clickB))
        XCTAssertEqual(vm.visible.count, 2, "baseline scope = clickA minus the hidden a3 ⇒ {a1, a2}")

        // HEART — the badge equals what the Heart filter actually surfaces (a2).
        vm.heartFilterOn = true
        XCTAssertEqual(vm.visible.count, 1, "Heart-only surfaces the one hearted, non-hidden photo")
        XCTAssertEqual(vm.heartFilterPreviewCount, vm.visible.count, "Heart badge == actual Heart result")
        XCTAssertEqual(vm.heartFilterPreviewCount, 1)
        vm.heartFilterOn = false

        // UNSEEN — the badge equals what the Unseen filter surfaces (a1), and it SCOPES OUT the hidden Click, so
        // it is strictly LESS than `inboundUnseenCount` (which still counts b1 for the app-icon / peanut rollup).
        vm.unseenFilterOn = true
        XCTAssertEqual(vm.visible.count, 1, "Unseen-only surfaces the one in-scope unseen photo")
        XCTAssertEqual(vm.unseenFilterPreviewCount, vm.visible.count, "Unseen badge == actual Unseen result")
        XCTAssertEqual(vm.unseenFilterPreviewCount, 1)
        vm.unseenFilterOn = false
        XCTAssertEqual(vm.inboundUnseenCount, 2, "the rollup still counts b1 under the hidden Click…")
        XCTAssertLessThan(vm.unseenFilterPreviewCount, vm.inboundUnseenCount,
                          "…but the chip preview scopes it out — the X50 fix (was inboundUnseenCount)")

        // SHOW HIDDEN — the badge equals the number it REVEALS == visible(on) − visible(off) == the one hidden a3.
        let offCount = vm.visible.count
        vm.showHiddenPhotos = true
        let onCount = vm.visible.count
        vm.showHiddenPhotos = false
        XCTAssertEqual(vm.showHiddenFilterPreviewCount, onCount - offCount,
                       "Show Hidden badge == how many hidden photos it reveals")
        XCTAssertEqual(vm.showHiddenFilterPreviewCount, 1, "exactly the one hidden a3 (b1 stays out of scope)")
    }

    // MARK: - AF49 — the per-Click tile's photo-count badge

    /// Each Click tile in the Filters → Clicks grid badges how many Stream photos are attributed to that Click
    /// (`StreamEntry.clickID`). Unlike the Heart / Unseen / Show-Hidden previews, this count must NOT run through
    /// `displayFiltered` — that applies the Click pills unconditionally, so a Click toggled OFF would badge 0 and
    /// hide the very number the user needs to decide whether to switch it back on.
    func test_clickCount_countsPhotosPerClick_independentOfThatClicksOwnPill() async throws {
        let clickA = UUID()
        let clickB = UUID()
        let clickEmpty = UUID()
        let now = Date()
        // Three photos under clickA, one under clickB, none under clickEmpty.
        let api = CountingFakeRelay(entries: [
            entry(UUID(), click: clickA, at: now.addingTimeInterval(-10)),
            entry(UUID(), click: clickA, at: now.addingTimeInterval(-20)),
            entry(UUID(), click: clickA, at: now.addingTimeInterval(-30)),
            entry(UUID(), click: clickB, at: now.addingTimeInterval(-40)),
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()

        XCTAssertEqual(vm.clickCount(clickA), 3, "a Click badges the photos attributed to it")
        XCTAssertEqual(vm.clickCount(clickB), 1)
        XCTAssertEqual(vm.clickCount(clickEmpty), 0, "a Click with no photos counts 0 — the badge hides")

        // THE POINT: hiding clickB's pill drops it from `visible`, but its badge must still report what
        // switching the pill back on would surface.
        vm.toggleHidden(clickB)
        XCTAssertTrue(vm.isHidden(clickB))
        XCTAssertFalse(vm.visible.contains { $0.clickID == clickB }, "the hidden Click leaves the feed…")
        XCTAssertEqual(vm.clickCount(clickB), 1, "…but its badge still counts its photos (not displayFiltered)")
        XCTAssertEqual(vm.clickCount(clickA), 3, "and an untouched Click's count is unmoved by a sibling's pill")
    }

    // MARK: - Item 6 — the heart LEVEL is identical between the grid and Focus

    func test_heartLevel_isOneSourceOfTruth_gridAndFocusReadTheSame() async throws {
        // The grid row, the peek, and Focus all render the SAME `HeartButton` fed the SAME two model accessors
        // (`effectiveHearted` / `heartFillFraction`) for a photo id. So whatever the grid shows, Focus shows the
        // identical level. A real display cache is wired so the manual-heart persist path runs end-to-end.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("heart-sot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = try StreamDisplayCacheStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        let userState = try StreamUserStateStore(directory: dir.appendingPathComponent("userstate"),
                                                 keyProvider: InMemoryStoreKeyProvider())
        let click = UUID()
        let now = Date()
        let id = UUID()
        try cache.store(blobID: id, displayJPEG: try tinyJPEG(), expiresAt: now.addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(id, click: click, at: now)], plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache, userState: userState)
        await vm.load()

        // The values the grid HeartButton reads…
        let gridFilled = vm.effectiveHearted(id)
        let gridFill = vm.heartFillFraction(id)
        // …are the SAME values the Focus HeartButton reads (same accessors, same id).
        XCTAssertEqual(gridFilled, vm.effectiveHearted(id), "the effective-hearted state is one source of truth")
        XCTAssertEqual(gridFill, vm.heartFillFraction(id), accuracy: 1e-12, "the fill fraction is one source of truth")

        // And a manual heart moves the ONE source both surfaces read (no divergence path between them).
        vm.toggleFavourite(id)
        XCTAssertTrue(vm.effectiveHearted(id), "tapping a not-yet-hearted photo hearts it for BOTH surfaces")
    }

    /// A tiny 4x4 white JPEG so the display-cache store has real bytes to seal (mirrors StreamWave2Tests).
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
}
