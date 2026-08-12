import CoreGraphics
import Foundation

/// The text `VideoAssociationProbe` produces for a human and for a chart, in one file.
///
/// THE CONTROL CHECK IS THE MOST IMPORTANT THING IN HERE, and it is printed before any result. The control
/// row is today's rule at today's threshold, so it must reproduce every sealed timeline EXACTLY — same
/// number of tracks, and the same observations grouped into the same tracks. If it does not, the harness is
/// measuring something other than what the renderer did, every other row is worthless, and this file says so
/// in a banner rather than printing numbers that look fine.
///
/// PURE. Every input is a parameter, including the clock, so the whole report is unit-testable and two runs
/// over the same clips produce the same bytes apart from the timestamp line.
enum VideoAssociationProbeReport {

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

    // MARK: - The sweep

    /// IoU thresholds swept, including the CONTROL. 0.3 is today's `VideoTrackAnalyser.continueIoU`; the
    /// others bracket it far enough on both sides to show whether the defect is a THRESHOLD problem (in
    /// which case a lower threshold fixes it and the metric is fine) or a METRIC problem (in which case
    /// dropping the threshold merges strangers long before it re-knits one person).
    static let defaultIoUThresholds: [Double] = [0.05, 0.1, 0.2, 0.3, 0.5]

    /// Centroid tolerances swept, in predicted face-widths per frame of gap. Bracketed around "half a face
    /// width" because that is roughly where a real face's frame-to-frame motion sits at 30 fps, and run out
    /// to 2.0 so the table shows where the gate stops discriminating and starts merging everyone.
    static let defaultCentroidTolerances: [Double] = [0.25, 0.5, 0.75, 1.0, 1.5, 2.0]

    /// Scale bands swept — the allowed linear size ratio between detection and prediction, per frame of gap.
    /// 1.5 is BELOW the `1/sqrt(0.3) = 1.83x` bound IoU@0.3 imposes, so it is the row that shows a
    /// scale-normalised gate can be STRICTER than today's rule on size and still fix the splits, because it
    /// gates on the residual after prediction rather than on raw overlap. 4.0 is deliberately permissive.
    static let defaultScaleBands: [Double] = [1.5, 2.0, 3.0, 4.0]

    /// The full sweep: every IoU threshold, then every (tolerance, band) pair. The control is guaranteed
    /// present — a report without it cannot state its own validity.
    static func defaultRules(iouThresholds: [Double] = defaultIoUThresholds,
                             centroidTolerances: [Double] = defaultCentroidTolerances,
                             scaleBands: [Double] = defaultScaleBands) -> [VideoAssociationProbe.Rule] {
        var thresholds = iouThresholds
        if !thresholds.contains(VideoTrackAnalyser.continueIoU) {
            thresholds.append(VideoTrackAnalyser.continueIoU)
        }
        var rules = thresholds.sorted().map { VideoAssociationProbe.Rule.iou(threshold: $0) }
        for band in scaleBands {
            for tolerance in centroidTolerances {
                rules.append(.scaleNormalised(centroidTolerance: tolerance, scaleBand: band))
            }
        }
        return rules
    }

    /// ISO-8601 UTC with an explicit POSIX locale, matching `videorender-diag.txt` and the sweep-cadence
    /// report, so two devices in two regions produce stamps that sort and diff against each other.
    static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f
    }()

    // MARK: - Build

    /// One rule's result across every clip.
    struct RuleResult: Sendable {
        let rule: VideoAssociationProbe.Rule
        let perClip: [VideoAssociationProbe.ClipResult]
        /// Pooled fragmentation, built by CONCATENATING the per-clip distributions and reading the same
        /// computed properties over them — never by merging the clips into one timeline and re-walking,
        /// which would invent handoffs between the last track of one clip and the first of the next.
        let pooled: VideoTrackTimeline.MissedFrameStats
        let contestedDetections: Int
        /// Nil when this rule has no near-tie margin to test — see
        /// `VideoAssociationProbe.ClipResult.marginAmbiguousDetections`. Printed as `n/a`, never as `0`.
        let marginAmbiguousDetections: Int?
        /// Clips whose replay under this rule did NOT reproduce the sealed partition. Only meaningful for
        /// the control, where it must be zero.
        let clipsDivergingFromSealed: Int
        let failClosedFrameConflicts: Int
    }

    static func run(clips: [ClipInput], rules: [VideoAssociationProbe.Rule]) -> [RuleResult] {
        rules.map { rule in
            let perClip = clips.map {
                VideoAssociationProbe.replay($0.timeline, clipID: $0.id, rule: rule)
            }
            let pooled = VideoTrackTimeline.MissedFrameStats(
                trackCount: perClip.reduce(0) { $0 + $1.stats.trackCount },
                observationCounts: perClip.flatMap(\.stats.observationCounts).sorted(),
                handoffGaps: perClip.flatMap(\.stats.handoffGaps).sorted())
            return RuleResult(
                rule: rule,
                perClip: perClip,
                pooled: pooled,
                contestedDetections: perClip.reduce(0) { $0 + $1.contestedDetections },
                // Nil for the whole rule when the rule does not define the margin, rather than a sum that
                // silently treats "not measured" as zero. `reduce` over nils would do exactly that.
                marginAmbiguousDetections: perClip.compactMap(\.marginAmbiguousDetections).isEmpty
                    ? nil
                    : perClip.reduce(0) { $0 + ($1.marginAmbiguousDetections ?? 0) },
                clipsDivergingFromSealed: perClip.filter { !$0.matchesSealedPartition }.count,
                failClosedFrameConflicts: perClip.reduce(0) { $0 + $1.failClosedFrameConflicts })
        }
    }

    /// Build the whole report.
    static func build(clips: [ClipInput],
                      rules: [VideoAssociationProbe.Rule] = defaultRules(),
                      generatedAt: Date,
                      buildNumber: String?) -> String {
        var out: [String] = []
        out.append("=== myClick association-metric probe ===")
        out.append("generated \(timestampFormatter.string(from: generatedAt))")
        if let buildNumber { out.append("build \(buildNumber)") }
        out.append("")
        out.append(contentsOf: preamble)
        out.append("")

        let results = run(clips: clips, rules: rules)
        let control = results.first { $0.rule.isControl }

        out.append(contentsOf: totalsBlock(clips: clips))
        out.append("")
        out.append(contentsOf: constantsBlock)
        out.append("")
        out.append(contentsOf: controlBlock(clips: clips, control: control))
        out.append("")
        out.append(contentsOf: sweepTable(results))
        out.append("")
        out.append(contentsOf: perClipTable(clips: clips, results: results))
        out.append("")
        out.append(contentsOf: machineLines(clips: clips, results: results))
        out.append("")
        // Trim trailing whitespace on every line: invisible trailing spaces are exactly the kind of thing
        // that makes two otherwise identical runs diff.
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
        "  every frame the detector observed it on AND the box it had there. On any frame, Pass 1 turns each",
        "  detection into exactly one observation — appended to a track it continued, or carried by a track it",
        "  minted — so the union of all observations at frame f IS the detection set the detector returned at",
        "  frame f. That makes association RE-RUNNABLE offline, with no camera, no model and no re-render.",
        "",
        "  THE QUESTION IT ANSWERS. For any two boxes, IoU <= min(area)/max(area), so under a pure linear scale",
        "  change of factor k the best IoU obtainable — perfectly concentric — is 1/k^2. At today's threshold of",
        "  0.30 that makes association MATHEMATICALLY IMPOSSIBLE once a box grows more than 1.83x linear, however",
        "  well aimed it is. If that bound is what cuts one person into several tracks, then changing what the box",
        "  is drawn AROUND — a face box for a body mask — cannot fix it, because the bound is a property of the",
        "  metric and not of the region. If instead the splits are TRANSLATION failures, a body mask is a larger",
        "  box carrying the same world displacement over a smaller fraction of itself, and it would help.",
        "",
        "  THE BOUND IS A CEILING; NOTHING YET SHOWS IT BINDING. The five-clip device baseline this probe was",
        "  built for records frames and face WIDTHS but no box centres, so it cannot separate the two cases. The",
        "  only two break boundaries in it with a measured width on both sides — the consecutive single-frame",
        "  tracks in the walk clip, 223 -> 276 px and 276 -> 386 px — are growths of 1.24x and 1.40x, whose",
        "  best-possible IoU is 0.65 and 0.51, both well clear of the 0.30 gate. Those two splits cannot be",
        "  ceiling splits whatever the aim. A sealed timeline carries the full rect of every observation, which",
        "  is what makes this replay able to settle what the baseline could not.",
        "",
        "  IT IS MEASUREMENT ONLY. Nothing here is called from Pass 1, Pass 2, the obscure path or the recognition",
        "  path. No verdict, no box and no rendered pixel changes because this ran.",
        "",
        "  A HANDOFF is one track ending and the next beginning. For a track T, its SUCCESSOR is the track in the",
        "  SAME clip whose first frame is the smallest value strictly greater than T's last frame, and the gap is",
        "  successor.first - T.last - 1. A ZERO-GAP handoff — the successor beginning the very frame after T ended",
        "  — is the signature of one person cut in two. THE DEFINITION IS PURELY TEMPORAL, AND DELIBERATELY SO: it",
        "  does NOT check that the two boxes are anywhere near each other. Coupling this meter to the geometry the",
        "  tracker rewrite is about to change would destroy exactly the before/after comparability it exists for.",
        "  Do not \"improve\" it by adding a proximity test. It is the same definition, and the same code, as the",
        "  FRAGMENTATION block of sweep-cadence-replay.txt.",
        "",
        "  READ IT LIKE THIS. Fewer tracks is better ONLY down to the number of people who were actually in shot;",
        "  past that a rule is merging strangers, which is a worse failure than splitting one person because a",
        "  couple of confident matches then promote the whole merged track to KEEP (render-time clearance bounds",
        "  what a wrong keep can show, but the verdict is still wrong). contested is the counterweight:",
        "  it counts detections more than one track could legitimately have taken. A rule that collapses the track",
        "  count while running the contested count up is buying continuity with identity, not earning it.",
        "",
        "  AND HERE IS WHAT contested CANNOT SEE, because a counterweight nobody knows the limits of is worse",
        "  than none. It counts CHOICES, so it needs at least two admissible candidates to fire at all:",
        "    * A MERGE WITH NO COMPETITION IS INVISIBLE TO IT. A stranger's first detection landing on a",
        "      departed person's still-unexpired track, with that track the only candidate that passes the gate,",
        "      is the exact fail-open the expiry horizon exists to bound — and it registers as zero contested",
        "      while the track count, the handoffs and the zero-gap handoffs all improve. On the permissive",
        "      corner of the sweep (sn:2.00:4.0 admits drift of up to 8 predicted face-widths across a gap)",
        "      that failure would print as the best-looking row in the table. Judge a collapsed track count",
        "      against the PER CLIP block and against how many people were really in shot, never against this",
        "      column alone.",
        "    * IT CANNOT TELL A CORRECT CROSSING FROM A SWAPPED ONE. The replay carries geometry and no",
        "      identity, so two people swapped at a crossing produce exactly the same tracks, observations,",
        "      handoffs and contested count as two people followed correctly. contested says the rule was in a",
        "      position to swap them, and how often. It never says whether it did.",
        "  marginAmbiguous (machine-readable half) is production's own near-tie test and is IoU-only; it prints",
        "  n/a — never 0 — for the scale-normalised rules, which do not define it. On a timeline sealed BEFORE",
        "  the record became append-only (A88) it is also NOT comparable with the stored associationAmbiguous",
        "  flags: Pass 1 used to backtrack-clear those flags on any track it ended up KEEPING, so on such a",
        "  clip the stored flags are systematically fewer than the near-ties association really saw, and a gap",
        "  between the two is that erasure, not the probe over-reporting. Timelines sealed after A88 keep",
        "  every flag as raised, so on new clips the two columns can be read side by side.",
    ]

    // MARK: - Blocks

    private static func totalsBlock(clips: [ClipInput]) -> [String] {
        let frames = clips.reduce(0) { $0 + (($1.timeline.maxFrameIndex ?? -1) + 1) }
        let sealedTracks = clips.reduce(0) { $0 + $1.timeline.tracks.count }
        let observations = clips.reduce(0) { $0 + $1.timeline.tracks.reduce(0) { $0 + $1.observations.count } }
        return [
            "TOTALS",
            "  clips with a sealed timeline   \(clips.count)",
            "  frames (sum of per-clip)       \(frames)",
            "  observations (detections)      \(observations)",
            "  tracks as sealed on the device \(sealedTracks)",
        ]
    }

    /// THE THREE PRODUCTION CONSTANTS THE CONTROL RAN ON, recorded because the control does not pin them.
    ///
    /// The probe pins a COPY of production's association ALGORITHM, but every number that algorithm runs on
    /// is read live from `VideoTrackAnalyser` — it has to be, or the control could not reproduce timelines
    /// the device sealed at those values. The consequence is that retuning one of them (A67 names
    /// `trackExpiryFrames` as the one to tune when a bench exists) moves the CONTROL row with it: the next
    /// report's "before" is the retuned rule, the control still passes because both sides moved together,
    /// and nothing about the numbers says the baseline changed. So the file records them. TWO REPORTS ARE
    /// COMPARABLE ONLY WHERE THESE THREE MATCH.
    ///
    /// THE HEADING DELIBERATELY DOES NOT BEGIN "RULE". The machine-readable half is parsed by line prefix
    /// (`CLIP`, `RULE`, `CLIPRULE`, `CONSTANTS`), and a human heading of "RULE CONSTANTS ..." was picked up
    /// by a `RULE ` filter as a third rule row — caught by
    /// `test_report_marginAmbiguousReadsNotMeasuredForTheScaleNormalisedRules` while it was being written.
    /// Any heading added here has to stay clear of all four tokens.
    static let constantsBlock: [String] = [
        "PRODUCTION CONSTANTS THIS RUN USED",
        "  Read live from VideoTrackAnalyser, NOT frozen by the probe — the control has to run on the same",
        "  values the device sealed its timelines at. Retuning one of them moves the control row with it, so",
        "  two reports are comparable only where all three of these match.",
        "    continueIoU (control threshold)  \(dec(VideoTrackAnalyser.continueIoU, decimals: 2))",
        "    trackExpiryFrames (A67 horizon)  \(VideoTrackAnalyser.trackExpiryFrames)",
        "    ambiguityMargin (near-tie band)  \(dec(VideoTrackAnalyser.ambiguityMargin, decimals: 2))",
    ]

    /// THE VALIDITY CHECK. Printed before any result, and loud when it fails.
    private static func controlBlock(clips: [ClipInput], control: RuleResult?) -> [String] {
        var lines = [
            "CONTROL CHECK — does this harness reproduce what the renderer actually did?",
            "  The CONTROL is \(VideoAssociationProbe.Rule.iou(threshold: VideoTrackAnalyser.continueIoU).label)"
                + " — today's rule at today's threshold. Replayed over the sealed detections it must",
            "  reproduce each sealed timeline EXACTLY: the same number of tracks, and the same observations",
            "  grouped into the same tracks. It is compared on the partition, not on the count, because two",
            "  different groupings can share a count.",
            "",
        ]
        guard let control else {
            lines.append("  *** NO CONTROL ROW IN THIS RUN. The rule set handed to the report did not include")
            lines.append("      IoU@\(dec(VideoTrackAnalyser.continueIoU)). Nothing below can be trusted. ***")
            return lines
        }
        guard !clips.isEmpty else {
            lines.append("  No clip in the pocket carries a sealed Pass-1 timeline, so there was nothing to")
            lines.append("  replay and NOTHING BELOW MEANS ANYTHING. Shoot, let a clip finish rendering, re-run.")
            return lines
        }

        lines.append(controlRow(["clip", "frames", "sealed", "control", "verdict"]))
        for (clip, result) in zip(clips, control.perClip) {
            lines.append(controlRow([
                short(clip.id), "\(result.frameCount)",
                "\(result.sealedTrackCount)", "\(result.stats.trackCount)",
                result.matchesSealedPartition ? "PASS" : "FAIL",
            ]))
        }
        lines.append("")
        // A PARTITION MATCH IS NECESSARY AND NOT SUFFICIENT, so the verdict is one of three and never two
        // at once. A fail-closed conflict says the replay is KNOWN to have run some frames a way Pass 1
        // never could; on such a frame production may happen to have minted the same tracks the replay
        // minted, in which case the partitions agree and `clipsDivergingFromSealed` stays 0. Printing
        // "CONTROL PASSES" underneath the conflict warning — which is what this used to do — hands the
        // reader a clean verdict over a run the same block has just called wrong.
        if control.clipsDivergingFromSealed == 0 && control.failClosedFrameConflicts == 0 {
            lines.append("  CONTROL PASSES on all \(clips.count) clip(s): the replay reproduces the sealed partition")
            lines.append("  exactly, so every row below is a like-for-like substitution of the rule and nothing else.")
        } else if control.clipsDivergingFromSealed == 0 {
            lines.append("  ****************************************************************************")
            lines.append("  *** CONTROL FAILED — not on the partition, which matched, but on how it was reached.")
            lines.append("  ***")
            lines.append("  *** \(control.failClosedFrameConflicts) frame(s) carry a whole-frame fail-closed observation ALONGSIDE other")
            lines.append("  *** detections. Pass 1 cannot produce that — its fail-closed branch returns before any")
            lines.append("  *** other detection is recorded — so the heuristic that recognises those tracks has")
            lines.append("  *** misfired on a real face, and the replay skipped association on frames the device")
            lines.append("  *** associated on. The partitions agreeing anyway means production happened to mint")
            lines.append("  *** the same tracks there; it does NOT mean the replay ran the clip the device's way.")
            lines.append("  ***")
            lines.append("  *** EVERY OTHER ROW IN THIS FILE IS WORTHLESS. Do not read the sweep. The suspect is")
            lines.append("  *** VideoSweepCadenceReplay.isWholeFrameFailClosed, and the clip to look at is the one")
            lines.append("  *** with a real face detected at the frame origin that encloses every other box.")
            lines.append("  ****************************************************************************")
            return lines
        } else {
            lines.append("  ****************************************************************************")
            lines.append("  *** CONTROL FAILED on \(control.clipsDivergingFromSealed) of \(clips.count) clip(s).")
            lines.append("  ***")
            lines.append("  *** This harness is NOT reproducing what the renderer did, so EVERY OTHER ROW IN")
            lines.append("  *** THIS FILE IS WORTHLESS. Do not read the sweep. Do not quote the track counts.")
            lines.append("  ***")
            if control.failClosedFrameConflicts > 0 {
                lines.append("  *** \(control.failClosedFrameConflicts) frame(s) ALSO carry a whole-frame fail-closed observation alongside")
                lines.append("  *** other detections, which Pass 1 cannot produce — start there (cause 3 below).")
                lines.append("  ***")
            }
            lines.append("  *** The likely causes, in the order worth checking:")
            lines.append("  ***   1. Pass-1 association changed since this probe was written (the probe pins a")
            lines.append("  ***      COPY of the rule on purpose, so production moving away from it looks like")
            lines.append("  ***      this). VideoAssociationProbeTests drives the real analyser and would fail.")
            lines.append("  ***   2. Two candidate pairings with bit-identical overlap, resolved one way by")
            lines.append("  ***      production's unstable sort and the other by this replay's total order.")
            lines.append("  ***      The sealed timeline does not record the order the detector returned")
            lines.append("  ***      detections in, so the replay re-derives a canonical one; at an exact tie")
            lines.append("  ***      that choice can change the assignment and even the track count.")
            lines.append("  ***   3. The fail-closed heuristic MISSED a synthetic whole-frame track. Pass 1")
            lines.append("  ***      mints one when the detector returns nil, and runs no association on that")
            lines.append("  ***      frame; the replay must skip association there too. That track is")
            lines.append("  ***      recognised by shape alone (one observation, box at the origin enclosing")
            lines.append("  ***      the clip, the -1 no-score sentinel), so a whole-frame track that later")
            lines.append("  ***      ABSORBED a real detection no longer looks like one, and the replay then")
            lines.append("  ***      associates on a frame the device never associated on. The opposite")
            lines.append("  ***      direction — the heuristic firing on a REAL face — is counted separately")
            lines.append("  ***      and called out by name whenever it happens.")
            lines.append("  ***   4. A timeline that did not come from VideoTrackAnalyser at all: hand-built,")
            lines.append("  ***      or sealed by a build whose Pass 1 differed from this one.")
            lines.append("  ***")
            lines.append("  *** NOT A CAUSE, though it is the intuitive guess: a loupe Show-anyway correction.")
            lines.append("  *** applyingEditorialReveal / applyingEditorialObscure rewrite a track's verdict,")
            lines.append("  *** editorialReveal, personID and personName and NEVER its observations, so the")
            lines.append("  *** partition they leave behind is bit-identical and the control still passes.")
            lines.append("  *** VideoAssociationProbeTests pins that. Look elsewhere.")
            lines.append("  ****************************************************************************")
        }
        return lines
    }

    private static let controlColumnWidths = [10, 8, 8, 9, 9]
    private static func controlRow(_ cells: [String]) -> String {
        zip(cells, controlColumnWidths).map { pad($0, $1) }.joined()
    }

    private static let sweepColumnWidths = [16, 8, 6, 9, 10, 11, 10, 9, 8, 11, 8]
    private static func sweepRow(_ cells: [String]) -> String {
        zip(cells, sweepColumnWidths).map { pad($0, $1) }.joined()
    }

    private static func sweepTable(_ results: [RuleResult]) -> [String] {
        var lines = [
            "SWEEP — pooled across every clip.",
            "  tracks    total tracks the rule produced. The control's value is what shipped.",
            "  obs1..    the observations-per-track histogram; obs1 IS the single-observation-track count.",
            "  handoffs  tracks followed by a later-starting track in the same clip; zeroGap, those whose",
            "            successor began the very next frame.",
            "  contested detections more than one still-unclaimed track passed the gate for — the price a",
            "            looser rule pays in identity risk. Read it against tracks, never on its own.",
            "  medObs    median observations per track (pooled). \"-\" means no track had an observation.",
            "",
            sweepRow(["rule", "tracks", "obs1", "obs2to5", "obs6to30", "obs31plus",
                      "handoffs", "zeroGap", "medGap", "contested", "medObs"]),
        ]
        for r in results {
            let p = r.pooled
            lines.append(sweepRow([r.rule.label + (r.rule.isControl ? "*" : ""), "\(p.trackCount)"]
                + p.observationBuckets.map(String.init)
                + ["\(p.handoffCount)", "\(p.zeroGapHandoffs)", dec(p.medianHandoffGap),
                   "\(r.contestedDetections)", dec(p.medianObservations)]))
        }
        lines.append("")
        lines.append("  * = the CONTROL row (today's shipped rule).")
        return lines
    }

    /// THE TABLE THAT NAMES WHICH CLIP MOVED. A pooled count can fall because one rule fixed the one badly
    /// fragmenting clip or because it merged two people in every clip, and only the per-clip row separates
    /// those two readings.
    private static func perClipTable(clips: [ClipInput], results: [RuleResult]) -> [String] {
        guard !clips.isEmpty else { return ["PER CLIP — no clips."] }
        var lines = [
            "PER CLIP — tracks produced, one column per clip, in capture order.",
            "  The sealed row is what the device actually produced. A rule that fixes fragmentation moves a",
            "  column DOWN toward the number of people who were really in shot; a rule that merges strangers",
            "  moves every column down at once, including the clips that were never fragmented.",
            "",
        ]
        let widths = [16] + Array(repeating: 10, count: clips.count)
        func row(_ cells: [String]) -> String { zip(cells, widths).map { pad($0, $1) }.joined() }

        lines.append(row(["clip"] + clips.map { short($0.id) }))
        lines.append(row(["sealed"] + clips.map { "\($0.timeline.tracks.count)" }))
        for r in results {
            lines.append(row([r.rule.label + (r.rule.isControl ? "*" : "")]
                + r.perClip.map { "\($0.stats.trackCount)" }))
        }
        return lines
    }

    // MARK: - Machine-readable

    private static func machineLines(clips: [ClipInput], results: [RuleResult]) -> [String] {
        var lines = [
            "MACHINE-READABLE",
            "  CONSTANTS the three production values the control ran on. Two files are comparable only where",
            "           these match — see the PRODUCTION CONSTANTS block above.",
            "  CLIP     one per clip examined.",
            "  RULE     one per rule — the pooled row.",
            "  CLIPRULE one per (clip, rule) — the per-clip row, so a chart can be built from this file alone.",
            "",
            "  marginAmbiguous=n/a is NOT zero. It means the rule on that row has no near-tie margin to test:",
            "  the margin is a distance in IoU units, so it is defined for iou: rows and undefined for sn:",
            "  ones. A parser that reads n/a as 0 will report that the scale-normalised gate removed every",
            "  near-tie, when in fact it was never measured for it.",
            "CONSTANTS continueIoU=\(dec(VideoTrackAnalyser.continueIoU, decimals: 2))"
                + " trackExpiryFrames=\(VideoTrackAnalyser.trackExpiryFrames)"
                + " ambiguityMargin=\(dec(VideoTrackAnalyser.ambiguityMargin, decimals: 2))",
        ]
        for clip in clips {
            let frames = (clip.timeline.maxFrameIndex ?? -1) + 1
            lines.append("CLIP id=\(short(clip.id)) createdAt=\(timestampFormatter.string(from: clip.createdAt))"
                         + " frames=\(frames) tracks=\(clip.timeline.tracks.count)")
        }
        for r in results {
            let p = r.pooled
            lines.append("RULE rule=\(machineLabel(r.rule)) control=\(r.rule.isControl ? 1 : 0)"
                         + " tracks=\(p.trackCount) obs1=\(p.singleObservationTracks)"
                         + " handoffs=\(p.handoffCount) zeroGap=\(p.zeroGapHandoffs)"
                         + " medGap=\(dec(p.medianHandoffGap)) medObs=\(dec(p.medianObservations))"
                         + " contested=\(r.contestedDetections)"
                         + " marginAmbiguous=\(r.marginAmbiguousDetections.map(String.init) ?? notMeasured)"
                         + " divergingClips=\(r.clipsDivergingFromSealed)")
        }
        for r in results {
            for result in r.perClip {
                lines.append("CLIPRULE clip=\(short(result.clipID)) rule=\(machineLabel(r.rule))"
                             + " frames=\(result.frameCount) sealedTracks=\(result.sealedTrackCount)"
                             + " tracks=\(result.stats.trackCount)"
                             + " obs1=\(result.stats.singleObservationTracks)"
                             + " handoffs=\(result.stats.handoffCount)"
                             + " zeroGap=\(result.stats.zeroGapHandoffs)"
                             + " contested=\(result.contestedDetections)"
                             + " expired=\(result.expiredTrackCount)"
                             + " matchesSealed=\(result.matchesSealedPartition ? 1 : 0)")
            }
        }
        return lines
    }

    /// WHAT AN UNMEASURED FIELD PRINTS AS. Whitespace-free, so the machine-readable half stays parseable by
    /// splitting on spaces, and deliberately NOT a number: a parser that wants an Int here gets a loud
    /// failure rather than a zero that reads as a measurement. "Not measured" and "measured, and it was
    /// none" are different facts and this file does not let them print the same.
    static let notMeasured = "n/a"

    /// A rule as one whitespace-free token, so the machine-readable half stays parseable by splitting on
    /// spaces. `Rule.label` has a space in the scale-normalised case and is for the human table only.
    static func machineLabel(_ rule: VideoAssociationProbe.Rule) -> String {
        switch rule {
        case .iou(let t): return String(format: "iou:%.2f", locale: decimalLocale, t)
        case .scaleNormalised(let c, let b):
            return String(format: "sn:%.2f:%.1f", locale: decimalLocale, c, b)
        }
    }

    // MARK: - Formatting

    /// THE LOCALE EVERY DECIMAL IN THIS REPORT IS FORMATTED IN: none, i.e. the C locale, so the separator is
    /// a dot on every device. Same fact, same reason and same spelling as
    /// `VideoSweepCadenceReport.decimalLocale` — including why it is a NAMED CONSTANT rather than an
    /// unwritten property of the format call: whether a device-locale formatter shows up in the text depends
    /// on the region the host is set to (a default en_US simulator prints a dot either way; this project's
    /// own ZA-region devices print a comma), and a test may not rest on a host setting.
    static let decimalLocale: Locale? = nil

    /// A one-decimal statistic, or "-" when the distribution was empty — an absent distribution and a
    /// distribution of zeroes are not the same fact. `locale` exists only so a test can prove this honours
    /// the locale it is given instead of reaching for the device's. `decimals` widens it for the one caller
    /// that needs two — `ambiguityMargin` is 0.08, and one decimal would print it as 0.1, which is a
    /// different number.
    static func dec(_ value: Double?, locale: Locale? = VideoAssociationProbeReport.decimalLocale,
                    decimals: Int = 1) -> String {
        guard let value else { return "-" }
        return String(format: "%.\(decimals)f", locale: locale, value)
    }

    /// The first 8 hex characters of a UUID — enough to find the item in a log, short enough to keep a line
    /// readable. Ids are opaque local pocket ids; no name or biometric goes into this file.
    static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)).lowercased() }

    /// Right-align `text` in a field `width` wide. Over-long values are left intact (the column widens)
    /// rather than truncated — a truncated measurement is a wrong measurement.
    private static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }
}
