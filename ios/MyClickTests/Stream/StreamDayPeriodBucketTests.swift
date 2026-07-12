import XCTest
@testable import MyClick

/// Day-PERIOD bucketing (Morning / Afternoon / Evening) — replaces the adaptive gap clustering. These exercise
/// the pure `StreamDayPeriodBucket` function + its period rule and the period header label. No SwiftUI, no
/// gesture, no `Date()` now: every instant is built from `DateComponents` in a FIXED (UTC) calendar so the
/// period math is deterministic regardless of the machine timezone.
final class StreamDayPeriodBucketTests: XCTestCase {

    /// A fixed UTC calendar — the whole point is that the period math does not read the machine's timezone.
    private let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }()

    /// Build a fixed instant on 2026-06-23 (a Tuesday) unless another day is given.
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 23, month: Int = 6, year: Int = 2026) -> Date {
        cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// A tiny stand-in element carrying just a timestamp (the only thing the bucketer reads).
    private struct Item: Equatable { let id: Int; let at: Date }
    private func items(_ dates: [Date]) -> [Item] {
        dates.enumerated().map { Item(id: $0.offset, at: $0.element) }
    }

    // MARK: The period rule

    func test_period_morningAfternoonEvening() {
        XCTAssertEqual(StreamDayPeriodBucket.period(for: at(9), calendar: cal), .morning, "09:00 ⇒ Morning")
        XCTAssertEqual(StreamDayPeriodBucket.period(for: at(14), calendar: cal), .afternoon, "14:00 ⇒ Afternoon")
        XCTAssertEqual(StreamDayPeriodBucket.period(for: at(19), calendar: cal), .evening, "19:00 ⇒ Evening")
    }

    func test_period_lateNightIsEvening() {
        XCTAssertEqual(StreamDayPeriodBucket.period(for: at(1, 30), calendar: cal), .evening,
                       "01:30 reads as Evening (the tail of last night)")
    }

    func test_period_boundaryExacts_areInclusiveStarts() {
        XCTAssertEqual(StreamDayPeriodBucket.period(for: at(5, 0), calendar: cal), .morning, "05:00 ⇒ Morning start")
        XCTAssertEqual(StreamDayPeriodBucket.period(for: at(11, 59), calendar: cal), .morning, "11:59 still Morning")
        XCTAssertEqual(StreamDayPeriodBucket.period(for: at(12, 0), calendar: cal), .afternoon, "12:00 ⇒ Afternoon start")
        XCTAssertEqual(StreamDayPeriodBucket.period(for: at(16, 59), calendar: cal), .afternoon, "16:59 still Afternoon")
        XCTAssertEqual(StreamDayPeriodBucket.period(for: at(17, 0), calendar: cal), .evening, "17:00 ⇒ Evening start")
        XCTAssertEqual(StreamDayPeriodBucket.period(for: at(4, 59), calendar: cal), .evening, "04:59 still Evening")
    }

    // MARK: The activity day (pre-05:00 belongs to the previous day's Evening)

    func test_activityDay_lateNightIsPreviousCalendarDay() {
        // 01:30 on the 23rd belongs to the 22nd's Evening.
        let expected = cal.startOfDay(for: at(12, 0, day: 22))
        XCTAssertEqual(StreamDayPeriodBucket.activityDay(for: at(1, 30, day: 23), calendar: cal), expected,
                       "a pre-05:00 photo's activity day is the PREVIOUS calendar day")
    }

    func test_activityDay_daytimeIsSameCalendarDay() {
        XCTAssertEqual(StreamDayPeriodBucket.activityDay(for: at(9, day: 23), calendar: cal),
                       cal.startOfDay(for: at(12, 0, day: 23)),
                       "a 05:00-and-later photo's activity day is its own calendar day")
    }

    // MARK: Bucketing — grouping

    func test_twoPhotosSameDayAndPeriod_areOneBucket() {
        let clusters = StreamDayPeriodBucket.bucket(items([at(9, 0), at(11, 30)]), time: { $0.at }, calendar: cal)
        XCTAssertEqual(clusters.count, 1, "two photos in the same day+period ⇒ ONE bucket")
        XCTAssertEqual(clusters.first?.elements.count, 2)
    }

    func test_samePeriodDifferentDays_areTwoBuckets() {
        // 09:00 on the 22nd and 09:00 on the 23rd are both Morning but on DIFFERENT activity days ⇒ two buckets.
        let clusters = StreamDayPeriodBucket.bucket(items([at(9, day: 22), at(9, day: 23)]),
                                                    time: { $0.at }, calendar: cal)
        XCTAssertEqual(clusters.count, 2, "same period on two different days ⇒ two buckets")
    }

    func test_threePeriodsSameDay_areThreeBuckets() {
        let clusters = StreamDayPeriodBucket.bucket(items([at(9), at(14), at(19)]), time: { $0.at }, calendar: cal)
        XCTAssertEqual(clusters.count, 3, "Morning + Afternoon + Evening on one day ⇒ three buckets")
    }

    func test_lateNight_bucketsWithThePreviousEvening_notTheNewMorning() {
        // 20:00 on the 22nd and 01:30 on the 23rd are the SAME Evening (activity day = the 22nd); a 09:00 on the
        // 23rd is a fresh Morning bucket.
        let clusters = StreamDayPeriodBucket.bucket(items([at(20, day: 22), at(1, 30, day: 23), at(9, day: 23)]),
                                                    time: { $0.at }, calendar: cal)
        XCTAssertEqual(clusters.count, 2, "the small-hours photo joins the previous night, not the new morning")
        // Newest bucket first: bucket 0 is the 23rd's Morning (1 photo); bucket 1 is the 22nd's Evening (2 photos).
        XCTAssertEqual(clusters.map { $0.elements.count }, [1, 2])
    }

    // MARK: Ordering + stable head-index key (the exact old gap-cluster contract)

    func test_ordering_newestBucketFirst_earliestElementWithin() {
        // Input deliberately shuffled; output must be newest-bucket-first with earliest-first members.
        let morning = items([at(9), at(9, 30), at(10)])        // Morning: 3 photos
        let evening = items([at(19), at(19, 30)])              // Evening: 2 photos
        let shuffled = (morning + evening).shuffled()
        let clusters = StreamDayPeriodBucket.bucket(shuffled, time: { $0.at }, calendar: cal)
        XCTAssertEqual(clusters.count, 2)
        // Newest bucket (Evening) first.
        XCTAssertEqual(clusters.first?.elements.map { $0.at }.sorted(), evening.map { $0.at }.sorted())
        XCTAssertEqual(clusters.first?.elements.map { $0.at }, [at(19), at(19, 30)],
                       "Evening bucket is newest ⇒ comes first")
        // Earliest-first within a bucket (ascending time).
        let oldest = clusters.last!.elements
        XCTAssertTrue(zip(oldest, oldest.dropFirst()).allSatisfy { $0.at <= $1.at },
                      "elements are earliest-first within a bucket")
        XCTAssertEqual(oldest.map { $0.at }, [at(9), at(9, 30), at(10)])
    }

    func test_stableHeadIndexKey_isTheHeadsIndexInNewestFirstOrder() {
        // Buckets newest-first with sizes [Evening 2, Afternoon 1, Morning 3]. The head-index key of each bucket
        // is the running flat index from the top: 0, then 2, then 3.
        let entries = items([at(9), at(10), at(11)]          // Morning: 3
                            + [at(14)]                        // Afternoon: 1
                            + [at(19), at(20)])               // Evening: 2
        let clusters = StreamDayPeriodBucket.bucket(entries, time: { $0.at }, calendar: cal)
        XCTAssertEqual(clusters.map { $0.elements.count }, [2, 1, 3], "newest-first bucket sizes")
        XCTAssertEqual(clusters.map { $0.key }, [0, 2, 3],
                       "each key is the head's index in the full newest-first flat order")
    }

    func test_emptyAndSingle() {
        XCTAssertTrue(StreamDayPeriodBucket.bucket([Item](), time: { $0.at }, calendar: cal).isEmpty,
                      "empty input ⇒ no buckets")
        let clusters = StreamDayPeriodBucket.bucket(items([at(9)]), time: { $0.at }, calendar: cal)
        XCTAssertEqual(clusters.count, 1)
        XCTAssertEqual(clusters.first?.elements.count, 1)
        XCTAssertEqual(clusters.first?.key, 0)
    }

    // MARK: The period header label

    func test_label_todayMorningPlural() {
        let now = at(12, 0, day: 23)
        XCTAssertEqual(StreamDayPeriodBucket.label(for: at(9, day: 23), count: 3, now: now, calendar: cal),
                       "Today · Morning · 3 photos")
    }

    func test_label_yesterdayEveningPlural() {
        let now = at(12, 0, day: 23)
        XCTAssertEqual(StreamDayPeriodBucket.label(for: at(19, day: 22), count: 12, now: now, calendar: cal),
                       "Yesterday · Evening · 12 photos")
    }

    func test_label_lateNightReadsAsYesterdayEvening() {
        // A 01:30-on-the-23rd photo, viewed at noon on the 23rd, labels as the PREVIOUS night's Evening.
        let now = at(12, 0, day: 23)
        XCTAssertEqual(StreamDayPeriodBucket.label(for: at(1, 30, day: 23), count: 1, now: now, calendar: cal),
                       "Yesterday · Evening · 1 photo")
    }

    func test_label_olderSameYear_usesShortWeekdayDate_singular() {
        let now = at(12, 0, day: 23)
        let label = StreamDayPeriodBucket.label(for: at(14, day: 6), count: 1, now: now, calendar: cal)
        XCTAssertTrue(label.contains("Afternoon"), "older-day label carries the period: \(label)")
        XCTAssertTrue(label.hasSuffix("1 photo"), "singular count: \(label)")
        XCTAssertTrue(label.contains("6"), "older same-year day shows the day-of-month: \(label)")
        XCTAssertFalse(label.contains("Today") || label.contains("Yesterday"), "older is neither Today nor Yesterday")
        XCTAssertFalse(label.contains("2026"), "same-year older day omits the year: \(label)")
    }

    func test_label_differentYear_includesYear() {
        let now = at(12, 0, day: 23)
        let label = StreamDayPeriodBucket.label(for: at(9, day: 6, month: 1, year: 2025), count: 5,
                                                now: now, calendar: cal)
        XCTAssertTrue(label.contains("2025"), "a different-year day includes the year: \(label)")
        XCTAssertTrue(label.contains("Morning"), "carries the period: \(label)")
        XCTAssertTrue(label.hasSuffix("5 photos"), "plural count: \(label)")
    }

    func test_label_singularVsPlural() {
        let now = at(12, 0, day: 23)
        XCTAssertTrue(StreamDayPeriodBucket.label(for: at(9, day: 23), count: 1, now: now, calendar: cal)
            .hasSuffix("1 photo"), "count 1 ⇒ singular photo")
        XCTAssertTrue(StreamDayPeriodBucket.label(for: at(9, day: 23), count: 2, now: now, calendar: cal)
            .hasSuffix("2 photos"), "count > 1 ⇒ plural photos")
    }
}
