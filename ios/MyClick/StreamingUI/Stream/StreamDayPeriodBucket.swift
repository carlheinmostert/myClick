import Foundation

// MARK: - StreamDayPeriodBucket — day-PERIOD bucketing (Morning / Afternoon / Evening)
//
// The Stream used to group photos by an ADAPTIVE GAP rule (`StreamGapCluster`) — a run of consecutive photos
// stayed one cluster until the gap to the next was "meaningfully larger than the local rhythm". That fragments
// bursty real usage into many tiny buckets (a 23-photo burst inside two minutes became its own lonely bucket).
//
// A parent catching up on their kid's day does NOT think in timestamp bursts — they think "this morning",
// "this afternoon", "last night". So the grouping is now DETERMINISTIC by day-period: every photo maps to an
// "activity day" and one of three periods, and a bucket = (activityDay, period). A whole morning of bursts is
// ONE "Morning" bucket; the evening is one "Evening" bucket that spans naturally into the small hours.
//
// THE RULE (device-LOCAL timezone/calendar):
//   - Morning   = [05:00, 12:00) of that calendar day.
//   - Afternoon = [12:00, 17:00) of that calendar day.
//   - Evening   = [17:00, 05:00 next day) — spans past midnight; its ACTIVITY DAY is the calendar day the
//     evening STARTED. So a photo at 01:30 belongs to the PREVIOUS calendar day's Evening (late-night reads
//     as "last night").
//
// DECOUPLED FROM ZOOM (unchanged from the gap model): the result depends ONLY on the photos' timestamps + the
// period cut-offs below — never on the zoom rung. Zooming changes photo SIZE, not the grouping, so the buckets
// are STABLE as you pinch.
//
// PRIVACY: pure time math over already-listed entries. No store, no clock-now (the `now` used for the relative
// day token is injected, defaulted only at the UI call site), no server seam, no protocol, no EXIF/XMP.

/// The three day-periods a photo can land in. `label` is the user-facing word (no emoji, Title Case).
enum StreamDayPeriod: String, Equatable, CaseIterable {
    case morning = "Morning"
    case afternoon = "Afternoon"
    case evening = "Evening"

    /// The user-facing period word for a bucket header ("Morning" / "Afternoon" / "Evening").
    var label: String { rawValue }
}

/// The exposed period cut-offs — Carl dials these on real data (single home so the bucketing and the label can
/// never drift). Whole-hour boundaries in the device's LOCAL calendar. The Evening cut-off doubles as the
/// ACTIVITY-DAY boundary: an instant before `morningStartHour` belongs to the PREVIOUS day's Evening.
///
/// PRIVACY: a pure on-device grouping dial. Never a server seam, never EXIF/XMP, never a protocol value.
enum StreamPeriodBucketTuning {

    /// The hour Morning starts (and the day rolls over). Before this hour a photo is still the PREVIOUS day's
    /// Evening. 5 ⇒ anything from midnight to 04:59 reads as "last night".
    static let morningStartHour = 5

    /// The hour Afternoon starts. 12 ⇒ noon flips Morning → Afternoon.
    static let afternoonStartHour = 12

    /// The hour Evening starts. 17 ⇒ 5pm flips Afternoon → Evening; Evening then runs until `morningStartHour`
    /// the next calendar day.
    static let eveningStartHour = 17
}

enum StreamDayPeriodBucket {

    /// The period an instant falls in, in the given calendar's LOCAL time-of-day. Pre-`morningStartHour` reads
    /// as Evening (it is the tail of the previous day's Evening — see `activityDay`).
    static func period(for date: Date, calendar: Calendar = .current) -> StreamDayPeriod {
        let hour = calendar.component(.hour, from: date)
        if hour >= StreamPeriodBucketTuning.eveningStartHour { return .evening }        // 17:00 … 23:59
        if hour >= StreamPeriodBucketTuning.afternoonStartHour { return .afternoon }    // 12:00 … 16:59
        if hour >= StreamPeriodBucketTuning.morningStartHour { return .morning }        // 05:00 … 11:59
        return .evening                                                                 // 00:00 … 04:59 ⇒ last night
    }

    /// The ACTIVITY DAY (start-of-day) an instant belongs to. For 05:00-and-later it is the instant's own
    /// calendar day; for the pre-dawn tail of an Evening (before `morningStartHour`) it is the PREVIOUS calendar
    /// day — the day that Evening STARTED. This is the day the header's relative token ("Today" / "Yesterday" /
    /// "Mon 6") is computed from, so a 01:30 photo labels as the previous night, not the new morning.
    static func activityDay(for date: Date, calendar: Calendar = .current) -> Date {
        let startOfToday = calendar.startOfDay(for: date)
        let hour = calendar.component(.hour, from: date)
        guard hour < StreamPeriodBucketTuning.morningStartHour else { return startOfToday }
        return calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
    }

    /// Bucket `items` by (activityDay, period). `time` projects each item to its instant. The result is
    /// NEWEST-BUCKET-FIRST (top = Now, matching the feed + spine), and within each bucket the elements are
    /// EARLIEST-FIRST (left = oldest). The `key` of each bucket is the head (newest) element's index in the full
    /// newest-first flat order — a STABLE diff anchor. This EXACTLY reproduces the old `StreamGapCluster.cluster`
    /// contract (only the grouping RULE changed), so every downstream reader (`StreamBucketBoundaries`, the spine
    /// ticks, the continuous grid layout, `scrubBucketLabel`) is untouched.
    ///
    /// Because the period ranges partition the timeline with no gaps or overlaps AND the (activityDay, period)
    /// ordering is monotonic in absolute time, all items of a bucket are CONTIGUOUS once sorted by time — so a
    /// single consecutive-run walk yields the buckets directly.
    static func bucket<Element>(_ items: [Element],
                                time: (Element) -> Date,
                                calendar: Calendar = .current) -> [StreamCluster<Element>] {
        guard !items.isEmpty else { return [] }

        // Sort ASCENDING (oldest first) for the walk; we flip to newest-first at the end.
        let ascending = items.sorted { time($0) < time($1) }

        // Accumulate consecutive runs sharing the same (activityDay, period) identity.
        var runs: [[Element]] = []
        var current: [Element] = [ascending[0]]
        var currentKey = identity(for: time(ascending[0]), calendar: calendar)
        for i in 1..<ascending.count {
            let key = identity(for: time(ascending[i]), calendar: calendar)
            if key == currentKey {
                current.append(ascending[i])
            } else {
                runs.append(current)
                current = [ascending[i]]
                currentKey = key
            }
        }
        runs.append(current)

        // Flip to NEWEST-BUCKET-FIRST and assign each bucket a stable head-index key (the head's index in the
        // newest-first flat order) — identical to the old gap-cluster tail so the `key` semantics don't change.
        let newestFirst = runs.reversed().map { Array($0) }   // each run stays earliest-first internally
        var clusters: [StreamCluster<Element>] = []
        var flatIndex = 0
        for run in newestFirst {
            clusters.append(StreamCluster(key: flatIndex, elements: run))
            flatIndex += run.count
        }
        return clusters
    }

    /// The header label for a bucket: relative day + period + count, single-line, no emoji — e.g.
    /// "Today · Morning · 3 photos", "Yesterday · Evening · 12 photos", "Mon 6 · Afternoon · 3 photos". A photo
    /// whose activity day is in a DIFFERENT year includes the year ("Mon 6 Jan 2025 · …"). The day + period are
    /// derived from the bucket's own representative instant (respecting the pre-05:00 → previous-day Evening
    /// rule), so the label's day always matches the bucket. Singular "1 photo" vs plural "N photos".
    static func label(for date: Date, count: Int, now: Date = Date(), calendar: Calendar = .current) -> String {
        let day = activityDay(for: date, calendar: calendar)
        let per = period(for: date, calendar: calendar)
        let token = dayToken(for: day, now: now, calendar: calendar)
        let countWord = count == 1 ? "1 photo" : "\(count) photos"
        return "\(token) · \(per.label) · \(countWord)"
    }

    /// The relative day token for a bucket header — "Today" / "Yesterday", else a short "EEE d" ("Mon 6"), with
    /// the year appended ("EEE d MMM yyyy") when the activity day is in a different year than `now`. Computed
    /// from the ACTIVITY day (already resolved for the previous-day-Evening rule) against `now`'s calendar day.
    static func dayToken(for activityDay: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(activityDay, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(activityDay, inSameDayAs: yesterday) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: activityDay) == calendar.component(.year, from: now)
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone   // format in the SAME zone the day was resolved in (deterministic in tests)
        f.dateFormat = sameYear ? "EEE d" : "EEE d MMM yyyy"
        return f.string(from: activityDay)
    }

    // MARK: Bucket identity

    /// The equatable identity of the bucket an instant lands in: its activity day + period. Two instants share a
    /// bucket iff both match.
    private struct Identity: Equatable {
        let day: Date
        let period: StreamDayPeriod
    }

    private static func identity(for date: Date, calendar: Calendar) -> Identity {
        Identity(day: activityDay(for: date, calendar: calendar),
                 period: period(for: date, calendar: calendar))
    }
}

// MARK: - StreamCluster — the shared bucket container (moved here from StreamGapCluster when gap clustering was
// replaced by day-period bucketing). A single contiguous group the bucketing kept together, carrying a STABLE
// identity (`key`) so the rendering layer (the eager block + the `UICollectionView` section) can diff cleanly as
// the feed churns.
struct StreamCluster<Element> {
    /// A STABLE integer key for this bucket — the index, in the FULL sorted-descending (newest-first) visible
    /// order, of the bucket's HEAD (newest) element. The head is the bucket's stable anchor (a bucket's newest
    /// photo doesn't move as older photos arrive below it), so this key changes only when the bucket's head
    /// changes — exactly the diff signal the renderers want.
    let key: Int
    /// The bucket's elements, EARLIEST-FIRST within the bucket (so the grid lays them out left-to-right
    /// oldest→newest). Never empty.
    let elements: [Element]
}
