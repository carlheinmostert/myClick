import CoreGraphics
import Foundation

/// The text `VideoSweepCadenceReplay` produces for a human and for a chart, in one file.
///
/// TWO AUDIENCES, ONE PASS. The top half is a table somebody can read on a phone screen and say "at N=15 we
/// lose two faces, both under 40px wide, and everyone else is found within 9 frames". The bottom half is one
/// `CADENCE` line per cadence and one `TRACK` line per track, each carrying every cadence's verdict for that
/// track, so the same run can be charted later without re-reading anybody's pocket. The device is the only
/// place this data exists — the timelines live inside the encrypted pocket — so a run that produced only a
/// picture would have to be repeated to produce numbers.
///
/// A SECOND MEASUREMENT RIDES ALONG: the `FRAGMENTATION` block (A82). It has nothing to do with cadence — it
/// reads the same sealed timelines to say how badly the tracker splits ONE person into several tracks, which
/// PROTOCOL §8.15 turns into several independent keep-or-obscure verdicts on one human. It lives here because
/// this is the only reader that sees EVERY clip's timeline at once, and because the tracker rewrite needs a
/// BEFORE number from clips already shot: the per-render `videorender-diag.txt` line cannot supply one, since
/// a re-render of an existing clip is handed its stored timeline and never re-runs Pass 1. That file's `A82F`
/// section is the AFTER instrument; this block is the BEFORE instrument, and both are computed by
/// `VideoTrackTimeline.missedFrameStats()` so the two numbers are measured the same way.
///
/// PURE. Every input is a parameter, including the clock, so the whole report is unit-testable and two runs
/// over the same clips produce the same bytes apart from the timestamp line.
enum VideoSweepCadenceReport {

    /// One clip's contribution: its pocket id, when it was captured, and its sealed Pass-1 timeline.
    struct ClipInput: Sendable {
        let id: UUID
        let createdAt: Date
        let timeline: VideoTrackTimeline

        init(id: UUID, createdAt: Date, timeline: VideoTrackTimeline) {
            self.id = id
            self.createdAt = createdAt
            self.timeline = timeline
        }
    }

    /// The cadences the on-device dump runs. N=1 is not a candidate cadence — it is the SELF-CHECK: it means
    /// "the ensemble runs on every frame", i.e. today's behaviour, so it must always report zero lost and zero
    /// frames late. A run where the N=1 row is not clean is a broken replay, not a finding.
    static let defaultCadences = [1, 5, 10, 15, 20, 30, 45]

    /// ISO-8601 UTC with an explicit POSIX locale, matching `videorender-diag.txt`, so two devices in two
    /// regions produce stamps that sort and diff against each other.
    static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f
    }()

    /// Build the whole report.
    ///
    /// `clips` should already be filtered to items that HAVE a sealed timeline; a clip with an empty timeline
    /// is kept and reported with zero tracks rather than dropped, so the clip count in the report matches the
    /// number of clips actually examined.
    static func build(clips: [ClipInput],
                      cadences: [Int] = defaultCadences,
                      generatedAt: Date,
                      buildNumber: String?) -> String {
        var out: [String] = []
        out.append("=== myClick sweep-cadence replay ===")
        out.append("generated \(timestampFormatter.string(from: generatedAt))")
        if let buildNumber { out.append("build \(buildNumber)") }
        out.append("")
        out.append(contentsOf: preamble)
        out.append("")

        // Replay once per (clip, cadence) and keep everything — the summary, the per-cadence blocks and the
        // TRACK lines are three readings of the same fold, not three walks over the pocket.
        let cadences = cadences.filter { $0 >= 1 }.sorted()
        var perCadence: [Int: [(frameCount: Int, outcomes: [VideoSweepCadenceReplay.TrackOutcome])]] = [:]
        for n in cadences {
            perCadence[n] = clips.map { clip in
                (frameCount: (clip.timeline.maxFrameIndex ?? -1) + 1,
                 outcomes: VideoSweepCadenceReplay.replay(clip.timeline, cadence: n))
            }
        }
        let summaries = cadences.map { n in
            VideoSweepCadenceReplay.summarise(cadence: n, clipOutcomes: perCadence[n] ?? [])
        }

        out.append(contentsOf: totalsBlock(clips: clips, summaries: summaries))
        out.append("")
        out.append(contentsOf: summaryTable(summaries))
        out.append("")
        for (i, n) in cadences.enumerated() {
            out.append(contentsOf: cadenceBlock(summary: summaries[i], cadence: n,
                                                clips: clips, outcomes: perCadence[n] ?? []))
            out.append("")
        }
        out.append(contentsOf: fragmentationBlock(clips: clips))
        out.append("")
        out.append(contentsOf: machineLines(clips: clips, cadences: cadences,
                                            summaries: summaries, perCadence: perCadence))
        out.append("")
        // Trim trailing whitespace on every line. The centred group headings in the summary table pad to the
        // right of the last column, and invisible trailing spaces are exactly the kind of thing that makes two
        // otherwise identical runs diff.
        return out.map { line in
            var line = line
            while line.hasSuffix(" ") { line.removeLast() }
            return line
        }.joined(separator: "\n")
    }

    // MARK: - Prose

    private static let preamble = [
        "WHAT THIS IS",
        "  Every rendered clip in the pocket carries a sealed Pass-1 timeline recording, for each person-track,",
        "  every frame the FULL recall ensemble observed it on. This replays those timelines as if the ensemble",
        "  had run only on every Nth frame and NOTHING ELSE had found anybody. A track with no observation on any",
        "  sweep frame is reported LOST, and its face width is the number that answers \"how small is too small\".",
        "",
        "  IT IS A FLOOR, NOT AN ESTIMATE. A real between-sweep tracker can only find MORE than nothing, so every",
        "  track reported FOUND would be found regardless, and no later than the frames-late reported here. The",
        "  losses are an upper bound on losses. Do not read it as a prediction.",
        "",
        "  It measures DETECTION COVERAGE, not track continuity: it says whether a person would have been picked",
        "  up at all, not how association would have re-knitted sparser detections into tracks.",
        "",
        "  READ THE LOST COLUMN FIRST, AND THE LATE COLUMNS ONLY AGAINST IT. Frames-late covers the tracks that",
        "  were FOUND, so a coarser cadence can show a SMALLER lateness than a finer one — not because it noticed",
        "  people sooner, but because the ones it used to notice late it now never notices at all. Lateness is a",
        "  cost paid by the survivors; loss is the cost that matters.",
        "",
        "  N=1 is the self-check, not a candidate: it must always read 0 lost and 0 frames late.",
    ]

    // MARK: - Blocks

    private static func totalsBlock(clips: [ClipInput],
                                    summaries: [VideoSweepCadenceReplay.CadenceSummary]) -> [String] {
        // Every cadence sees the same tracks and frames, so any row carries the totals. Taking them from a row
        // rather than recounting means the header can never disagree with the table under it.
        let any = summaries.first
        let frames = clips.reduce(0) { $0 + ((($1.timeline.maxFrameIndex ?? -1)) + 1) }
        return [
            "TOTALS",
            "  clips with a sealed timeline   \(clips.count)",
            "  frames (sum of per-clip)       \(frames)",
            "  face tracks                    \(any?.trackCount ?? 0)",
            "  whole-frame fail-closed tracks \(any?.failClosedTrackCount ?? 0)",
            "      (frames where the detector returned nothing at all and the whole picture was obscured.",
            "       Not faces — counted here, and kept out of every face-width number below.)",
        ]
    }

    /// Column widths for the summary table, each INCLUDING its leading gap, so the header and the rows are laid
    /// out by the same numbers and cannot drift apart. A hand-spaced header that slides one column left is the
    /// classic way a table starts lying about which number is which.
    private static let summaryColumnWidths = [6, 9, 7, 10, 8, 8, 12, 6, 6]

    private static func summaryRow(_ cells: [String]) -> String {
        zip(cells, summaryColumnWidths).map { pad($0, $1) }.joined()
    }

    private static func summaryTable(_ summaries: [VideoSweepCadenceReplay.CadenceSummary]) -> [String] {
        // The two group headings span columns 4-6 and 7-9 respectively, centred over their own widths.
        let widthGroup = summaryColumnWidths[3...5].reduce(0, +)
        let lateGroup = summaryColumnWidths[6...8].reduce(0, +)
        var rows = [
            "SUMMARY",
            summaryRow(["N", "tracks", "lost"])
                + centre("lost face width px", widthGroup) + centre("frames late (found)", lateGroup),
            summaryRow(["", "", "", "min", "med", "max", "med", "p90", "max"]),
        ]
        for s in summaries {
            let w = s.lostWidths
            let late = s.framesLate.map(Double.init)
            rows.append(summaryRow([
                "\(s.cadence)", "\(s.trackCount)", "\(s.lostCount)",
                px(w.first), px(VideoSweepCadenceReplay.median(sorted: w)), px(w.last),
                intOrDash(VideoSweepCadenceReplay.median(sorted: late)),
                intOrDash(VideoSweepCadenceReplay.percentile(sorted: late, 0.9)),
                intOrDash(late.last),
            ]))
        }
        return rows
    }

    private static func cadenceBlock(summary s: VideoSweepCadenceReplay.CadenceSummary,
                                     cadence n: Int,
                                     clips: [ClipInput],
                                     outcomes: [(frameCount: Int, outcomes: [VideoSweepCadenceReplay.TrackOutcome])]) -> [String] {
        var lines = [
            "N=\(n) — the ensemble runs on frames 0, \(n), \(2 * n), ...",
            "  face tracks \(s.trackCount)   found \(s.trackCount - s.lostCount)   lost \(s.lostCount)",
        ]
        if s.lostCount == 0 {
            lines.append("  nothing lost at this cadence")
        } else {
            lines.append("  lost face width px (at first sighting): min \(px(s.lostWidths.first)) "
                         + "median \(px(VideoSweepCadenceReplay.median(sorted: s.lostWidths))) "
                         + "max \(px(s.lostWidths.last))")
            lines.append("  lost face width px (widest ever seen):  min \(px(s.lostWidestWidths.first)) "
                         + "median \(px(VideoSweepCadenceReplay.median(sorted: s.lostWidestWidths))) "
                         + "max \(px(s.lostWidestWidths.last))")
            let hist = VideoSweepCadenceReplay.widthHistogram(s.lostWidths)
            let labels = VideoSweepCadenceReplay.widthBucketLabels
            lines.append("  lost width histogram: "
                         + zip(labels, hist).map { "\($0):\($1)" }.joined(separator: "  "))
        }
        let late = s.framesLate.map(Double.init)
        lines.append("  frames late (found tracks): median \(intOrDash(VideoSweepCadenceReplay.median(sorted: late)))"
                     + "  p90 \(intOrDash(VideoSweepCadenceReplay.percentile(sorted: late, 0.9)))"
                     + "  max \(intOrDash(late.last))")
        lines.append("  whole-frame fail-closed tracks: \(s.failClosedTrackCount)"
                     + " (\(s.failClosedLostCount) would fall between sweeps)")

        // Name the lost ones. This is the line that turns a distribution into something actionable — it says
        // WHICH clip to go and look at. Capped so one bad clip cannot make the file unreadable.
        let lost = lostTrackLines(clips: clips, outcomes: outcomes)
        if !lost.isEmpty {
            lines.append("  lost tracks:")
            lines.append(contentsOf: lost.prefix(lostTrackListCap).map { "    \($0)" })
            if lost.count > lostTrackListCap {
                lines.append("    ... and \(lost.count - lostTrackListCap) more (every one is a TRACK line below)")
            }
        }
        return lines
    }

    /// How many lost tracks are named in full inside a cadence block. Every lost track always appears in the
    /// machine-readable `TRACK` lines regardless, so the cap costs no data.
    static let lostTrackListCap = 20

    private static func lostTrackLines(clips: [ClipInput],
                                       outcomes: [(frameCount: Int, outcomes: [VideoSweepCadenceReplay.TrackOutcome])]) -> [String] {
        var lines: [String] = []
        for (clip, per) in zip(clips, outcomes) {
            for o in per.outcomes where !o.wasFound && !o.isWholeFrameFailClosed {
                lines.append("clip \(short(clip.id)) track \(short(o.trackID))  "
                             + "w=\(px(o.firstObservedWidth)) h=\(px(o.firstObservedHeight)) "
                             + "widest=\(px(o.widestObservedWidth))  obs=\(o.observationCount)  "
                             + "frames \(o.firstObservedFrame)..\(o.lastObservedFrame)")
            }
        }
        return lines
    }

    // MARK: - Fragmentation (A82)

    /// How many non-zero handoff gaps are listed in full. Every gap is inside the medians and the counts
    /// regardless, so the cap costs no measurement — it only stops one pathological clip making the line
    /// unreadable.
    static let nonZeroGapListCap = 40

    /// Column widths for the fragmentation table, each INCLUDING its leading gap, so the header row and the
    /// value rows are laid out by the same numbers and cannot drift apart — same discipline, and the same
    /// reason, as `summaryColumnWidths`.
    private static let fragmentationColumnWidths = [10, 8, 7, 9, 10, 11, 10, 9, 8, 8]

    private static func fragmentationRow(_ cells: [String]) -> String {
        zip(cells, fragmentationColumnWidths).map { pad($0, $1) }.joined()
    }

    private static let fragmentationPreamble = [
        "FRAGMENTATION (A82) — how badly the tracker splits ONE person into several tracks.",
        "  PROTOCOL §8.15 gives ONE keep-or-obscure verdict per TRACK and applies it to every frame that track",
        "  appears in. A person split into fragments therefore collects INDEPENDENT verdicts, and can be blurred",
        "  in one fragment and clear in the next with nothing flagging it. This is the measurement the tracker",
        "  rewrite is judged against: the same numbers, before and after.",
        "",
        "  A HANDOFF is one track ending and the next one beginning. For a track T, its SUCCESSOR is the track",
        "  in the SAME clip whose first frame is the smallest value strictly greater than T's last frame, and",
        "  the gap is successor.first - T.last - 1. A track with no later-starting track has no successor and",
        "  contributes no handoff. A ZERO-GAP handoff — the successor beginning the very frame after T ended —",
        "  is the signature of one person cut in two, rather than two people passing through minutes apart.",
        "",
        "  THE DEFINITION IS PURELY TEMPORAL, AND DELIBERATELY SO. It does NOT check that the two boxes are",
        "  anywhere near each other. Coupling this meter to the geometry the tracker rewrite is about to change",
        "  would destroy exactly the before/after comparability the measurement exists for. Do not \"improve\" it",
        "  by adding a proximity test.",
        "",
        "  OVERLAPS FOLLOW THE SAME RULE. A track that starts and ends INSIDE another track's span still hands",
        "  off to the next track that starts after IT ends, and one track can be the successor of several",
        "  predecessors. Exactly one handoff per track that has any later-starting track; nothing is counted",
        "  twice.",
        "",
        "  obs1 / obs2to5 / obs6to30 / obs31plus are the observations-per-track histogram. obs1 IS the",
        "  single-observation track count — a track the detector reported ONCE. medGap and medObs are medians;",
        "  \"-\" means there was no such distribution at all, which is not the same fact as a median of zero.",
    ]

    private static func fragmentationBlock(clips: [ClipInput]) -> [String] {
        let perClip = clips.map { $0.timeline.missedFrameStats() }
        var lines = fragmentationPreamble
        lines.append("")
        lines.append(fragmentationRow(["clip", "tracks", "obs1", "obs2to5", "obs6to30", "obs31plus",
                                       "handoffs", "zeroGap", "medGap", "medObs"]))
        for (clip, s) in zip(clips, perClip) {
            lines.append(fragmentationRow([short(clip.id), "\(s.trackCount)"]
                + s.observationBuckets.map(String.init)
                + ["\(s.handoffCount)", "\(s.zeroGapHandoffs)",
                   dec(s.medianHandoffGap), dec(s.medianObservations)]))
        }

        // THE TOTALS ROW IS POOLED, NOT RE-WALKED. A handoff is defined WITHIN a clip, so merging every clip's
        // tracks into one timeline and re-running `missedFrameStats()` would invent handoffs between the last
        // track of one clip and the first track of the next. Concatenating the two distributions the per-clip
        // walks already produced and reading the SAME computed properties over them is the only spelling that
        // cannot do that — and it means there is one implementation of every number here, not two.
        let pooled = VideoTrackTimeline.MissedFrameStats(
            trackCount: perClip.reduce(0) { $0 + $1.trackCount },
            observationCounts: perClip.flatMap(\.observationCounts).sorted(),
            handoffGaps: perClip.flatMap(\.handoffGaps).sorted())
        lines.append(fragmentationRow(["TOTAL", "\(pooled.trackCount)"]
            + pooled.observationBuckets.map(String.init)
            + ["\(pooled.handoffCount)", "\(pooled.zeroGapHandoffs)",
               dec(pooled.medianHandoffGap), dec(pooled.medianObservations)]))
        lines.append("")

        // BOTH MEDIANS, AND THIS IS NOT REDUNDANCY. One long single-track clip drags the pooled figure — a
        // 152-observation track is 152 entries' worth of nothing-went-wrong in a pool whose other clips are
        // fragments — while the mean of per-clip medians lets that clip count once. The two answer different
        // questions and printing both ends the argument about which one the file meant.
        let clipMedianObs = perClip.compactMap(\.medianObservations)
        let clipMedianGaps = perClip.compactMap(\.medianHandoffGap)
        lines.append("  observations per track: pooled median \(dec(pooled.medianObservations))"
                     + "   mean of per-clip medians \(dec(mean(clipMedianObs)))"
                     + "   (\(clipMedianObs.count) of \(clips.count) clips have a track)")
        lines.append("  handoff gap:            pooled median \(dec(pooled.medianHandoffGap))"
                     + "   mean of per-clip medians \(dec(mean(clipMedianGaps)))"
                     + "   (\(clipMedianGaps.count) of \(clips.count) clips have a handoff)")

        // NAME THE NON-ZERO GAPS. A median of zero over thirteen handoffs says nothing about the three that
        // were not zero, and those are the ones that say "this was a re-acquisition after a real absence"
        // rather than a split. Listing them is what makes the two readings separable by eye.
        let nonZero = pooled.handoffGaps.filter { $0 > 0 }
        if pooled.handoffCount == 0 {
            lines.append("  no handoffs: no track in any clip is followed by a later-starting track")
        } else if nonZero.isEmpty {
            lines.append("  every handoff is zero-gap: each successor began the very frame after its predecessor")
        } else {
            let listed = nonZero.prefix(nonZeroGapListCap).map(String.init).joined(separator: ", ")
            let more = nonZero.count > nonZeroGapListCap
                ? " ... and \(nonZero.count - nonZeroGapListCap) more" : ""
            lines.append("  non-zero handoff gaps (frames): \(listed)\(more)")
        }
        return lines
    }

    // MARK: - Machine-readable

    private static func machineLines(clips: [ClipInput],
                                     cadences: [Int],
                                     summaries: [VideoSweepCadenceReplay.CadenceSummary],
                                     perCadence: [Int: [(frameCount: Int, outcomes: [VideoSweepCadenceReplay.TrackOutcome])]]) -> [String] {
        var lines = [
            "MACHINE-READABLE",
            "  CLIP    one per clip examined.",
            "  CADENCE one per N — the aggregate row.",
            "  TRACK   one per track. `at=` carries EVERY cadence's verdict for that track (N:framesLate, or",
            "          N:LOST), so a width-versus-loss chart for all cadences comes from the TRACK lines alone.",
        ]
        for clip in clips {
            let frames = (clip.timeline.maxFrameIndex ?? -1) + 1
            lines.append("CLIP id=\(short(clip.id)) createdAt=\(timestampFormatter.string(from: clip.createdAt))"
                         + " frames=\(frames) tracks=\(clip.timeline.tracks.count)")
        }
        for s in summaries {
            let late = s.framesLate.map(Double.init)
            lines.append("CADENCE n=\(s.cadence) clips=\(s.clipCount) frames=\(s.frameCount)"
                         + " tracks=\(s.trackCount) lost=\(s.lostCount)"
                         + " lostWidthMin=\(px(s.lostWidths.first))"
                         + " lostWidthMed=\(px(VideoSweepCadenceReplay.median(sorted: s.lostWidths)))"
                         + " lostWidthMax=\(px(s.lostWidths.last))"
                         + " lateMed=\(intOrDash(VideoSweepCadenceReplay.median(sorted: late)))"
                         + " lateP90=\(intOrDash(VideoSweepCadenceReplay.percentile(sorted: late, 0.9)))"
                         + " lateMax=\(intOrDash(late.last))"
                         + " failClosed=\(s.failClosedTrackCount) failClosedLost=\(s.failClosedLostCount)")
        }
        // Outcome arrays are index-aligned with `clip.timeline.tracks` (replay maps over it), and every cadence
        // replays the same timeline, so the same index is the same track across cadences.
        for (clipIndex, clip) in clips.enumerated() {
            for trackIndex in clip.timeline.tracks.indices {
                guard let first = cadences.first,
                      let o = perCadence[first]?[clipIndex].outcomes[safe: trackIndex] else { continue }
                let at = cadences.map { n -> String in
                    guard let outcome = perCadence[n]?[clipIndex].outcomes[safe: trackIndex] else { return "\(n):?" }
                    return "\(n):" + (outcome.framesLate.map(String.init) ?? "LOST")
                }.joined(separator: ",")
                lines.append("TRACK clip=\(short(clip.id)) track=\(short(o.trackID))"
                             + " w=\(px(o.firstObservedWidth)) h=\(px(o.firstObservedHeight))"
                             + " widest=\(px(o.widestObservedWidth))"
                             + " obs=\(o.observationCount) first=\(o.firstObservedFrame) last=\(o.lastObservedFrame)"
                             + " failClosed=\(o.isWholeFrameFailClosed ? 1 : 0)"
                             + " at=\(at)")
            }
        }
        return lines
    }

    // MARK: - Formatting

    /// A pixel measurement to one decimal, or "-" when there is no measurement. `String(format:)` with no
    /// locale argument formats in the C locale, so the decimal separator is a dot on every device — a comma
    /// would break the machine-readable half on a European phone. Same property `decimalLocale` names for
    /// `dec`; spelled without the parameter here because this one carries no A82 median a test drives.
    private static func px(_ value: Double?) -> String {
        guard let value else { return "-" }
        return String(format: "%.1f", value)
    }

    /// A whole-number statistic, or "-" when the distribution is empty. Frames-late is a frame COUNT; a median
    /// of 3.5 frames is rounded to nearest rather than printed as a fraction of a frame that cannot exist.
    private static func intOrDash(_ value: Double?) -> String {
        guard let value else { return "-" }
        return String(Int(value.rounded()))
    }

    /// THE LOCALE EVERY DECIMAL IN THIS REPORT IS FORMATTED IN: none, i.e. the C locale, so the separator is a
    /// dot on every device. Same fact, same reason and same spelling as `VideoRenderWorker.diagDecimalLocale`
    /// — including why it is a NAMED CONSTANT rather than an unwritten property of the format call: whether a
    /// device-locale formatter shows up in the text depends on the region the host is set to (a default en_US
    /// simulator prints a dot either way; this project's own ZA-region devices print a comma), and a test may
    /// not rest on a host setting. Naming it makes it assertable, and `dec` taking it as a parameter it must
    /// honour makes a hard-coded locale in the body assertable too.
    ///
    /// It is duplicated here rather than read off `VideoRenderWorker` deliberately: this file is a dev-tool
    /// READER, and pointing it at the render lane for a formatting constant is a dependency the other way
    /// round from the one that belongs. Same call the `median` comment in `VideoTrackTimeline` makes.
    static let decimalLocale: Locale? = nil

    /// A one-decimal statistic, or "-" when the distribution was empty. Same arithmetic as `px` and the same
    /// C-locale reasoning, under its own name because the A82 block's medians are TRACKS and FRAMES, not
    /// pixels — and unlike `intOrDash` they keep the `.5`, because the median of an even-sized set of frame
    /// counts genuinely is a half and rounding it away invents a number nobody measured.
    ///
    /// `locale` defaults to `decimalLocale` and exists only so a test can prove this function honours the
    /// locale it is given instead of reaching for the device's.
    static func dec(_ value: Double?,
                    locale: Locale? = VideoSweepCadenceReport.decimalLocale) -> String {
        guard let value else { return "-" }
        return String(format: "%.1f", locale: locale, value)
    }

    /// Arithmetic mean, or nil for an empty set — so "no clip had one" prints as "-" rather than as zero.
    private static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// The first 8 hex characters of a UUID — enough to find the item in a log, short enough to keep a line
    /// readable. Ids are opaque local pocket ids; no name or biometric goes into this file.
    private static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)).lowercased() }

    /// Right-align `text` in a field `width` wide. Hand-rolled rather than `String(format: "%7@", ...)`
    /// because that spelling relies on Swift's String-to-NSString bridging for `%@`, which is a needless
    /// dependency in a file whose entire job is to produce stable, diffable bytes. Over-long values are left
    /// intact (the column widens) rather than truncated — a truncated measurement is a wrong measurement.
    private static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }

    /// Centre `text` in a field `width` wide, extra space going to the right. Used only for the summary
    /// table's two group headings, which sit over three columns each.
    private static func centre(_ text: String, _ width: Int) -> String {
        guard text.count < width else { return text }
        let left = (width - text.count) / 2
        return String(repeating: " ", count: left) + text
            + String(repeating: " ", count: width - text.count - left)
    }
}

private extension Array {
    /// Bounds-checked subscript. Used only where two parallel arrays are believed index-aligned; returning nil
    /// makes a drift show up as a missing line rather than as a crash in a diagnostic tool.
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
