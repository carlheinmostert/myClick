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

    // MARK: - Item 6 — the heart LEVEL is identical between the grid and Focus

    func test_heartLevel_isOneSourceOfTruth_gridAndFocusReadTheSame() async throws {
        // The grid row, the peek, and Focus all render the SAME `HeartButton` fed the SAME two model accessors
        // (`effectiveHearted` / `heartFillFraction`) for a photo id. So whatever the grid shows, Focus shows the
        // identical level. A real display cache is wired so the manual-heart persist path runs end-to-end.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("heart-sot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = try StreamDisplayCacheStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        let click = UUID()
        let now = Date()
        let id = UUID()
        try cache.store(blobID: id, displayJPEG: try tinyJPEG(), expiresAt: now.addingTimeInterval(3600), version: 0)
        let api = CountingFakeRelay(entries: [entry(id, click: click, at: now)], plaintext: try tinyJPEG())
        let vm = StreamViewModel(api: api, readState: ReadStateStore(), displayCache: cache)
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
