import XCTest
@testable import MyClick

/// X21 — Option C scrub bucket strip: fraction → `bucketLabel` mapping + settle-duration contract.
@MainActor
final class StreamScrubBucketStripTests: XCTestCase {

    private func entry(_ id: BlobID, click: ClickID, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1, version: 0)
    }

    func test_scrubStripTiming_settleIsAboutPointThreeSeconds() {
        XCTAssertEqual(StreamScrubBucketStripTiming.settleDuration, 0.3, accuracy: 1e-9)
        XCTAssertLessThan(StreamScrubBucketStripTiming.appearDuration,
                          StreamScrubBucketStripTiming.settleDuration)
    }

    func test_scrubBucketLabel_feedLevel_mapsFractionToPhotoTime() async throws {
        let click = UUID()
        let cal = Calendar.current
        let base = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 10))!
        let newest = UUID(), oldest = UUID()
        let api = CountingFakeRelay(entries: [
            entry(newest, click: click, at: base),
            entry(oldest, click: click, at: base.addingTimeInterval(-600)),
        ])
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.setZoom(.feed)
        XCTAssertTrue(vm.isFeedLevel)
        XCTAssertEqual(vm.spineMarks.count, 2)
        let top = vm.scrubBucketLabel(forFraction: 0)
        let bottom = vm.scrubBucketLabel(forFraction: 1)
        XCTAssertEqual(top, vm.bucketLabel([vm.visible[0]]),
                       "fraction 0 ⇒ newest feed-row label")
        XCTAssertEqual(bottom, vm.bucketLabel([vm.visible[1]]),
                       "fraction 1 ⇒ oldest feed-row label")
        XCTAssertNotEqual(top, bottom, "endpoints must resolve to different photos")
    }

    func test_scrubBucketLabel_zoomedOut_mapsFractionToClusterLabel() async throws {
        let click = UUID()
        let cal = Calendar.current
        let base = cal.date(from: DateComponents(year: 2026, month: 6, day: 23, hour: 8))!
        var entries: [StreamEntry] = []
        for i in 0..<5 {
            entries.append(entry(UUID(), click: click, at: base.addingTimeInterval(Double(i) * 6)))
        }
        let later = base.addingTimeInterval(3 * 3600)
        for i in 0..<5 {
            entries.append(entry(UUID(), click: click, at: later.addingTimeInterval(Double(i) * 6)))
        }
        let api = CountingFakeRelay(entries: entries)
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.setRung(3)
        XCTAssertFalse(vm.isFeedLevel)
        let groups = vm.clusters()
        XCTAssertEqual(groups.count, 2, "two bursts ⇒ two clusters")
        XCTAssertEqual(vm.spineMarks.count, 2)
        let top = vm.scrubBucketLabel(forFraction: 0)
        let bottom = vm.scrubBucketLabel(forFraction: 1)
        XCTAssertEqual(top, vm.bucketLabel(groups[0].entries),
                       "fraction 0 ⇒ newest cluster's bucketLabel")
        XCTAssertEqual(bottom, vm.bucketLabel(groups[1].entries),
                       "fraction 1 ⇒ oldest cluster's bucketLabel")
        XCTAssertNotEqual(top, bottom)
        XCTAssertTrue(top.contains("photos") || bottom.contains("photos"),
                      "multi-photo clusters carry a count suffix")
    }

    func test_scrubBucketLabel_emptyFeed_isEmptyString() async throws {
        let vm = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        await vm.load()
        XCTAssertEqual(vm.scrubBucketLabel(forFraction: 0.5), "")
    }
}
