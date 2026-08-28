import CoreGraphics
import Foundation
import RecognitionKit

/// The per-observation identity progression of every sealed Pass-1 track, as text.
///
/// THE ONE QUESTION IT EXISTS TO SETTLE. A face marker on a developed clip reads `Carl (0.16)` on a person
/// who is NOT Carl. The name and the score come from two different places — the name from the TRACK, the
/// score from ONE OBSERVATION — so that marker is produced identically by two upstream causes, and nothing
/// that ships today separates them:
///
///   1. ASSOCIATION ERROR — her detections were pulled into HIS track, so one track holds two people. The
///      track's name is his, correctly matched on his own frames; her frames sit inside it scoring 0.16 and
///      never matching anything. A TRACKER problem.
///   2. FALSE ACCEPT — her OWN track matched him at or above the operating threshold on some frame, which
///      promoted the whole track, and 0.16 is simply a later, worse frame. A RECOGNITION problem at the
///      operating point, and considerably more serious than (1).
///
/// The field that separates them is `promote=` — the FIRST observation on the track that carries
/// `isMatch`. In case (1) it sits on a frame where the box is his and every subsequent large jump in box
/// position marks where the track changed people. In case (2) it sits on her own track at a score at or
/// above the threshold, and the boxes never jump. `maxJump` is the corroborating evidence: a track that
/// follows one person does not teleport, and one that holds two does.
///
/// IT READS AND PRINTS. NOTHING ELSE. No verdict, no timeline, no render and no rendered pixel changes
/// because this ran; nothing in the render path calls into it.
///
/// PURE. Every input is a parameter, including the clock, so the whole report is unit-testable and two runs
/// over the same clips produce the same bytes apart from the timestamp line.
///
/// IT PRINTS PEOPLE'S NAMES, WHICH ITS NEIGHBOURS DELIBERATELY DO NOT. `sweep-cadence-replay.txt` and
/// `association-probe.txt` both state that no name goes into them; this one carries `name="..."` on every
/// promoted track, and the difference is the whole point rather than an oversight — the defect under
/// investigation IS a name appearing on the wrong person, and a file that withheld the name could not show
/// which track carried it. That is also why the writer (`VideoIdentityProgressionDump`) is gated `#if DEBUG`
/// on top of `#if MYCLICK_DEVELOPER`, exactly like its two neighbours: the type does not exist in Release or
/// in the dev-TestFlight build at all.
enum VideoIdentityProgressionReport {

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

    /// THE "THIS TRACK PROBABLY HOLDS TWO PEOPLE" LINE, in face widths of centre-to-centre movement between
    /// two CONSECUTIVE observations.
    ///
    /// A face at 30 fps moves a small fraction of its own width per frame — a full width per frame is a head
    /// crossing its own diameter in 33 ms. 1.5 is set well past that so ordinary fast motion, a camera whip
    /// and a re-acquisition after a short gap all stay under it, and only a box landing somewhere genuinely
    /// unrelated goes over. It is a READING AID AND NOTHING ELSE: no verdict, no obscuring and no code path
    /// anywhere reads it, so a badly chosen value costs a misleading count in one dev file and nothing more.
    static let twoPeopleJumpThreshold: Double = 1.5

    /// ISO-8601 UTC with an explicit POSIX locale, matching `videorender-diag.txt`, the sweep-cadence report
    /// and the association probe, so two devices in two regions produce stamps that sort and diff.
    static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f
    }()

    // MARK: - The derived quantities

    /// One person's qualifying-match count on one track — a `qual=` entry (see
    /// `TrackReading.qualifyingTally`).
    struct PersonTally: Equatable, Sendable {
        let personID: UUID
        let qualifyingCount: Int
    }

    /// The largest centre-to-centre move between two consecutive observations, and where it happened.
    struct CentroidJump: Equatable, Sendable {
        /// The distance in FACE WIDTHS — the raw centre distance divided by the mean of the two boxes'
        /// widths. Normalised because the raw pixel distance is meaningless on its own: the same jump is
        /// nothing for a face filling the frame and a teleport for a face 30 px wide.
        let faceWidths: Double
        let fromFrame: Int
        let toFrame: Int
    }

    /// Everything this report derives from ONE sealed track. Computed once and read by both halves of the
    /// file, so the header line and the per-clip summary cannot disagree about the same track.
    struct TrackReading: Sendable {
        let id: UUID
        let firstFrame: Int?
        let lastFrame: Int?
        let observationCount: Int
        let verdict: VideoTrackVerdict
        let personID: UUID?
        let personName: String?
        let editorialReveal: Bool

        /// The highest similarity any observation on this track carries.
        ///
        /// DERIVED, NOT STORED, AND THAT IS NOT A SHORTCUT. `VideoTrack` has no best-similarity field and
        /// Pass 1 no longer keeps one anywhere (the analyser's private copy went with the A88 rewrite it
        /// existed to feed) — the sealed timeline's only record is the observations themselves. Max over
        /// the observations is therefore the same number, not an approximation of it.
        ///
        /// The `-1` sentinel a whole-frame fail-closed observation carries (`VideoTrackAnalyser.ingest`,
        /// detector returned nil) is NOT filtered out: a track whose only observation is the synthetic
        /// whole-frame box genuinely has no score, and printing -1 says exactly that.
        let bestSimilarity: Double?

        /// THE FIELD THAT SEPARATES AN ASSOCIATION ERROR FROM A FALSE ACCEPT: the earliest observation on
        /// this track carrying `isMatch`, or nil when the track was never promoted.
        ///
        /// FIRST, NOT BEST. The question is where in the track the identity claim BEGAN. Since G11 no
        /// single frame hands a track its identity — `finalize` derives it from the whole record (the
        /// unique per-person argmax of QUALIFYING matches, at least `minPromotionMatches` of them;
        /// `qualifyingTally` below holds the arithmetic) — so on a mixed-person track the first match may
        /// not even be of the promoted person; the `pid` column on the observation rows names who each
        /// match was of. The highest-scoring frame is a different question with a different answer, and
        /// `bestSimilarity` above already answers it.
        ///
        /// Taken as the smallest FRAME INDEX rather than the first array element. The analyser appends in
        /// ascending frame order so the two agree on anything it produced; going by frame index means a
        /// hand-built or re-ordered timeline cannot make this field quietly wrong.
        let promotingObservation: VideoTrackObservation?

        let matchedObservationCount: Int
        let ambiguousObservationCount: Int

        /// How many observations carry EXACTLY `bestSimilarity` — the LEGACY-RECORD TELL, kept because old
        /// timelines cannot be un-falsified.
        ///
        /// REWRITES NO LONGER HAPPEN FOR NEW SEALS (A88). `VideoTrackAnalyser.finalize` used to
        /// backtrack-correct a KEPT track: every observation flagged `associationAmbiguous` was rewritten
        /// to `isMatch: true` with `similarity: max(own, track.bestSimilarity)` and its ambiguous flag
        /// CLEARED — so an observation that never matched anything ended up looking exactly like the one
        /// that promoted the track, sitting EARLIER in the timeline. Every such rewrite landed on the
        /// track's best score, so on a timeline sealed BEFORE the rewrite was removed, a value above 1
        /// means rewrites happened and `promote=` may be one of them; a value of 1 means the promoting
        /// observation is the genuine article. On a timeline sealed AFTER, the record is append-only truth
        /// and a value above 1 is an honest coincidence of scores, nothing more.
        ///
        /// The old rewrite is also why `ambiguous=` reads LOW on legacy keep tracks — the flags it counts
        /// were cleared at seal time. `VideoAssociationProbeReport`'s preamble makes the same point about
        /// the same (now historical) erasure.
        let observationsAtBestSimilarity: Int

        let maxCentroidJump: CentroidJump?

        /// G11 — THE PER-PERSON QUALIFYING TALLY behind the promotion verdict: for every person this
        /// track's record names (any observation's `personID`, plus the track's own promoted identity),
        /// how many QUALIFYING matches — `isMatch` with a `personID` — the sealed record holds for them.
        /// `finalize` promotes the unique argmax of exactly this tally at `minPromotionMatches` or above
        /// (ties promote nobody), so the line's `qual=` field is the promotion rule's own arithmetic read
        /// back — which is what lets the recall price of the person-scoped rule be read off a device dump:
        /// a kept track survives the rule iff its top entry is unique and at/above the floor. A promoted
        /// person showing 0 here is the legacy/hand-built tell that identity and evidence have parted
        /// company. Ordered by count DESCENDING, then id ascending, so the promoted person normally reads
        /// first and two runs print identically.
        let qualifyingTally: [PersonTally]

        /// G12 — how many continuity segments the backfill index cut this track into (0 for a track
        /// gate 0 excludes: unpromoted, or an editorial reveal), and how many evidence-less observations
        /// the backfill cleared on it (`VideoTrack.isBackfillBeneficiary` — the same definition
        /// `clearanceStats` counts and the render clears by, so the line and the pixels cannot disagree).
        let continuitySegments: Int
        let backfilledObservations: Int

        /// Whether Pass 1 gave this track an identity. `finalize` writes `personID` onto a track exactly
        /// when it decided `keep` (since A87 at least `minPromotionMatches` matches; since G11
        /// person-scoped — that many QUALIFYING matches of one person, the unique argmax), so a non-nil id
        /// on a sealed track IS the promotion fact and not a proxy for it.
        /// `personName` is included for a timeline written by something other than the analyser; the
        /// analyser always sets both together.
        var isPromoted: Bool { personID != nil || personName != nil }

        /// Whether this track's boxes move further between two consecutive observations than one person can.
        var jumpsLikeTwoPeople: Bool {
            (maxCentroidJump?.faceWidths ?? 0) > twoPeopleJumpThreshold
        }
    }

    /// Derive everything this report says about one track. Pure; no ordering assumption beyond the frame
    /// indices the observations carry. `backfill` is the enclosing TIMELINE's continuity index (the G12
    /// rival barrier reads other tracks' rects, so a lone track cannot compute its own); the
    /// single-argument convenience below serves the track-in-isolation tests with a single-track index.
    static func read(_ track: VideoTrack, backfill: ContinuityBackfill) -> TrackReading {
        let observations = track.observations
        let best = observations.map(\.similarity).max()
        return TrackReading(
            id: track.id,
            firstFrame: observations.map(\.frameIndex).min(),
            lastFrame: observations.map(\.frameIndex).max(),
            observationCount: observations.count,
            verdict: track.verdict,
            personID: track.personID,
            personName: track.personName,
            editorialReveal: track.editorialReveal == true,
            bestSimilarity: best,
            promotingObservation: promotingObservation(observations),
            matchedObservationCount: observations.filter(\.isMatch).count,
            ambiguousObservationCount: observations.filter(\.associationAmbiguous).count,
            // `best` is drawn from this same array, so an exact `==` is a comparison of a value against
            // itself and carries none of the usual floating-point-equality hazard.
            observationsAtBestSimilarity: best.map { b in observations.filter { $0.similarity == b }.count } ?? 0,
            maxCentroidJump: maxCentroidJump(observations),
            qualifyingTally: qualifyingTally(track),
            continuitySegments: backfill.segmentsByTrack[track.id] ?? 0,
            backfilledObservations: observations
                .filter { track.isBackfillBeneficiary($0, backfill: backfill) }.count)
    }

    /// One track read against a SINGLE-TRACK index — correct wherever the track genuinely stands alone
    /// (no rival can exist), and the shape every track-level unit test uses. `build` reads whole clips
    /// through the timeline's own index instead, never through this.
    static func read(_ track: VideoTrack) -> TrackReading {
        read(track, backfill: VideoTrackTimeline(tracks: [track]).continuityBackfill())
    }

    /// G11 — the per-person qualifying tally (see `TrackReading.qualifyingTally` for what it means and why
    /// it is ordered). The people counted are the union of every observation's `personID` and the track's
    /// own promoted identity, so a promoted person with no qualifying match still appears — at 0, which is
    /// the tell — while a track that names nobody yields an empty tally.
    static func qualifyingTally(_ track: VideoTrack) -> [PersonTally] {
        var people = Set(track.observations.compactMap(\.personID))
        if let promoted = track.personID { people.insert(promoted) }
        return people.map { person in
            PersonTally(
                personID: person,
                qualifyingCount: track.observations.filter { $0.isMatch && $0.personID == person }.count)
        }.sorted {
            $0.qualifyingCount != $1.qualifyingCount
                ? $0.qualifyingCount > $1.qualifyingCount
                : $0.personID.uuidString < $1.personID.uuidString
        }
    }

    /// The earliest matched observation, or nil when the track was never promoted. See
    /// `TrackReading.promotingObservation` for why it is FIRST and why it goes by frame index.
    static func promotingObservation(_ observations: [VideoTrackObservation]) -> VideoTrackObservation? {
        observations.filter(\.isMatch).min { $0.frameIndex < $1.frameIndex }
    }

    /// The largest centre-to-centre move between CONSECUTIVE observations, in face widths.
    ///
    /// CONSECUTIVE MEANS ADJACENT IN THE TRACK, NOT ADJACENT IN TIME. A track with a gap in it is compared
    /// across the gap, which is correct for the question being asked — "did this track change people?" — and
    /// is also where a legitimately large value comes from, so the pair of frames is reported alongside the
    /// number and the per-observation rows below show the gap.
    ///
    /// Nil when there are fewer than two observations (there is no move to measure) and for any pair whose
    /// mean width is zero (no denominator; a degenerate box, which the analyser cannot produce). Nil is
    /// printed as "-" and never as 0.0: "not measurable" and "measured, and it did not move" are different
    /// facts.
    static func maxCentroidJump(_ observations: [VideoTrackObservation]) -> CentroidJump? {
        var best: CentroidJump?
        for (a, b) in zip(observations, observations.dropFirst()) {
            // THE ONE JUMP ARITHMETIC — `ContinuityBackfill.centroidJumpFaceWidths`, the same function
            // the G12 jump barrier cuts segments on, so this diag and that rule cannot disagree about how
            // a jump is measured. It lives on the CORE type and this reader delegates to it (a core model
            // reaching into a dev report would invert the dependency — the same rule `MissedFrameStats`
            // states about its median).
            guard let jump = ContinuityBackfill.centroidJumpFaceWidths(a, b) else { continue }
            if jump > (best?.faceWidths ?? -.infinity) {
                best = CentroidJump(faceWidths: jump, fromFrame: a.frameIndex, toFrame: b.frameIndex)
            }
        }
        return best
    }

    // MARK: - Build

    /// Build the whole report. Clips are printed OLDEST FIRST, so the newest clip — the one somebody has
    /// just shot and come looking for — is at the bottom of the file.
    static func build(clips: [ClipInput],
                      generatedAt: Date,
                      buildNumber: String?) -> String {
        var out: [String] = []
        out.append("=== myClick track identity progression ===")
        out.append("generated \(timestampFormatter.string(from: generatedAt))")
        if let buildNumber { out.append("build \(buildNumber)") }
        out.append("")
        out.append(contentsOf: preamble)
        out.append("")

        let ordered = clips.sorted { $0.createdAt < $1.createdAt }
        // Each clip's tracks are read against the CLIP TIMELINE's own continuity index (G12) — the rival
        // barrier is a cross-track fact, so per-track indices would under-report the holds.
        let readings = ordered.map { clip -> [TrackReading] in
            let backfill = clip.timeline.continuityBackfill()
            return clip.timeline.tracks.map { read($0, backfill: backfill) }
        }

        out.append(contentsOf: totalsBlock(clips: ordered, readings: readings))
        out.append("")
        out.append(contentsOf: summaryTable(clips: ordered, readings: readings))
        out.append("")
        for (clip, trackReadings) in zip(ordered, readings) {
            out.append(contentsOf: clipBlock(clip: clip, readings: trackReadings))
            out.append("")
        }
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
        "  Every rendered clip in the pocket carries a sealed Pass-1 timeline: one TRACK per person the",
        "  tracker followed, and inside it one OBSERVATION per frame the detector found that person on. This",
        "  prints every one of them, in order, with the identity decision attached. Nothing is re-run and",
        "  nothing is re-rendered — it is the sealed record, read out loud.",
        "",
        "  THE NAME ON A MARKER COMES FROM THE TRACK. THE SCORE COMES FROM ONE OBSERVATION. They are two",
        "  different facts printed side by side, and a marker reading `Carl (0.16)` is what you get when the",
        "  track is named Carl and the observation under the marker scored 0.16 against him — which is a",
        "  score that correctly did NOT match. The matcher declining at 0.16 is the matcher working. The",
        "  question this file answers is why a track carrying his name had her observation inside it at all.",
        "",
        "  READ `promote=` FIRST. IT IS THE FIELD THIS FILE WAS BUILT FOR. It is the FIRST observation on the",
        "  track that carries isMatch — where the identity claim began. (Since G11 the identity itself is the",
        "  per-person argmax of qualifying matches — see qual= below — so on a mixed-person track the first",
        "  match may not be of the promoted person; the pid column on the rows names who each match was of.)",
        "  Two upstream causes produce an identical wrong marker, and this one field tells them apart:",
        "",
        "    ASSOCIATION ERROR — her detections were pulled into HIS track. One track, two people. `promote=`",
        "      sits on a frame whose box is HIS, at a real score; her observations are the low-scoring ones",
        "      later in the same track, and `maxJump` is large because the box had to travel from one person",
        "      to the other. A tracker problem.",
        "",
        "    FALSE ACCEPT — her OWN track matched him at or above the operating threshold on some frame, and",
        "      the 0.16 is just a later, worse frame on the same track. `promote=` sits at or above the",
        "      threshold, `maxJump` stays small, and the track follows one person throughout. A recognition",
        "      problem at the operating point, and much the more serious of the two.",
        "",
        "  THE QUICKEST FIRST CUT IS TO COUNT THE TRACKS CARRYING THE NAME. One track with his name, holding",
        "  boxes on both people, is an association error. TWO tracks with his name — one of them following",
        "  her — means BOTH were promoted, and the question narrows to what promoted the second one: her own",
        "  face scoring at or above the bar (a false accept), or one of HIS detections landing in her track",
        "  (an association error in the other direction, which looks identical on the marker). `promote=` and",
        "  `maxJump` on that track separate those two — a promoting frame whose box sits where the OTHER",
        "  person was is an association error however high it scored.",
        "",
        "  FINDING THE NUMBER YOU SAW ON SCREEN. A marker's score is the track's observation at the POSTER",
        "  frame — the lowest frame index any track in the clip was observed on, usually 0 — so it is the",
        "  FIRST row under that track below. A marker showing a name at all means that track was promoted,",
        "  whatever the score printed beside it: the name is gated on the whole-track verdict and the score",
        "  is one frame's own.",
        "",
        "  `promote=none` means the track was never promoted — it carries no identity and every frame of it",
        "  was obscured. A track with verdict=keep and promote=none is not a contradiction ONLY when",
        "  editorial=1: a loupe Show-anyway reveal clears the identity and keeps the verdict.",
        "",
        "  AND HERE IS WHERE `promote=` CAN LIE TO YOU ON AN OLD CLIP, so read `atBest=` next to it. Before",
        "  the sealed record became append-only (A88), finalize() backtrack-corrected a KEPT track: every",
        "  observation flagged association-ambiguous was rewritten to isMatch with the track's BEST",
        "  similarity, and its ambiguous flag was cleared. A rewritten observation is indistinguishable from",
        "  a genuine match and sits EARLIER in the track. Every rewrite landed on the same value, so on a",
        "  clip sealed before the change, atBest=1 means `promote=` is the genuine promoting frame and",
        "  atBest>1 means rewrites happened and `promote=` may be one of them; `ambiguous=` also reads LOW",
        "  on those keep tracks, because the flags it counts were erased at seal time. Clips sealed after",
        "  the change carry no rewrites: what was recorded is what is printed.",
        "",
        "  maxJump IS IN FACE WIDTHS, not pixels: the centre-to-centre distance between two CONSECUTIVE",
        "  observations, divided by the mean of the two boxes' widths. A face moves a fraction of its own",
        "  width per frame, so a track that follows one person stays well under 1; a track that changed",
        "  people shows one large value at the frame it changed. Consecutive means adjacent IN THE TRACK, so",
        "  a jump measured across a gap of many frames can be legitimately large — the frame pair is printed",
        "  with it and the rows below show the gap.",
        "",
        "  pid AND corr ARE THE PER-OBSERVATION IDENTITY COLUMNS (G11). pid is the first 4 hex of the person",
        "  this observation MATCHED (`-` when it matched nobody), so a track that holds two people's matches",
        "  shows two different pids down its rows — the change of hands, on the rows themselves. corr is the",
        "  observation's SEALED corroboration score — its bare-channel cosine against the person the track",
        "  was promoted to — and `-` means none was sealed (every observation of an obscure track, and every",
        "  record sealed before the field existed). A corr of -1.00 is the sealed sentinel: evidence was",
        "  supplied and the promoted person had no bare capture in it.",
        "",
        "  qual= IS THE PROMOTION ARITHMETIC, READ BACK. Promotion is person-scoped (G11): a track keeps",
        "  only when ONE person accounts for at least the promotion floor of QUALIFYING matches (a match",
        "  that names a person), the identity is that unique argmax, and an exact tie promotes nobody.",
        "  qual= prints the per-person tally the sealed record holds, count-descending — a kept track reads",
        "  its promoted person first, and on a clip sealed BEFORE the person-scoped rule the tally shows",
        "  what that rule WOULD decide: a kept track whose top entry is under the floor, tied, or another",
        "  person's is one the rule takes back.",
        "",
        "  segs= AND backfilled= ARE THE G12 CONTINUITY READOUT. A promoted track is cut into continuity",
        "  segments at barriers (an ambiguous observation, a jump of more than 0.75 face widths — the same",
        "  arithmetic as maxJump —, a gap of more than 20 frames, a rival track within 1.25 widths); inside",
        "  a segment holding two or more anchors, evidence-less observations render CLEAR, capped 60 frames",
        "  past the outermost anchors. segs= is how many segments the track was cut into (0 = unpromoted or",
        "  editorial: backfill gives such a track nothing) and backfilled= how many evidence-less",
        "  observations that cleared. A marker over a backfilled frame shows `bf` instead of a score in a",
        "  developer build: the frame's own cosine describes nothing about why it is clear.",
        "",
        "  A SCORE OF -1.00 IS NOT A SCORE. It is the no-score sentinel Pass 1 writes when the DETECTOR",
        "  returned nothing at all for a frame and the whole picture was obscured fail-closed: one",
        "  observation, a box the size of the frame, no face and nothing scored. A track whose best is -1.00",
        "  is one of those synthetic whole-frame tracks and not a person.",
        "",
        "  WHAT IS NOT IN HERE. The sealed timeline does not record the threshold the render actually ran at",
        "  (it is live-bound per render), so the constant printed below is the SHIPPED DEFAULT and not proof",
        "  of what this clip used. It also carries no embedding and no pixels: every similarity is the score",
        "  Pass 1 computed at the time, and nothing here can be re-scored.",
    ]

    // MARK: - Blocks

    private static func totalsBlock(clips: [ClipInput], readings: [[TrackReading]]) -> [String] {
        let frames = clips.reduce(0) { $0 + (($1.timeline.maxFrameIndex ?? -1) + 1) }
        let flat = readings.flatMap { $0 }
        let observations = flat.reduce(0) { $0 + $1.observationCount }
        return [
            "TOTALS",
            "  clips with a sealed timeline   \(clips.count)",
            "  frames (sum of per-clip)       \(frames)",
            "  observations (detections)      \(observations)",
            "  tracks as sealed on the device \(flat.count)",
            "  tracks promoted to an identity \(flat.filter(\.isPromoted).count)",
            "  tracks whose box jumps > \(dec(twoPeopleJumpThreshold, decimals: 1)) face widths between consecutive observations: "
                + "\(flat.filter(\.jumpsLikeTwoPeople).count)",
            "      (the \"this track probably holds two people\" count)",
            "",
            "PRODUCTION CONSTANT (context only — the timeline does not record what this clip ran at)",
            "  Matcher.defaultThreshold (shipped match bar)  \(dec(Matcher.defaultThreshold, decimals: 2))",
        ]
    }

    /// Column widths for the per-clip summary, each INCLUDING its leading gap, so the header and the rows
    /// are laid out by the same numbers and cannot drift apart.
    private static let summaryColumnWidths = [10, 22, 8, 8, 10, 8]

    private static func summaryRow(_ cells: [String]) -> String {
        zip(cells, summaryColumnWidths).map { pad($0, $1) }.joined()
    }

    private static func summaryTable(clips: [ClipInput], readings: [[TrackReading]]) -> [String] {
        guard !clips.isEmpty else {
            return ["PER CLIP",
                    "  No clip in the pocket carries a sealed Pass-1 timeline, so there was nothing to read.",
                    "  Shoot, let a clip finish rendering, then run it again."]
        }
        var lines = [
            "PER CLIP — oldest first, so the clip you just shot is the LAST block in this file.",
            "  promoted  tracks that carry an identity.",
            "  jumpy     tracks whose box moves more than \(dec(twoPeopleJumpThreshold, decimals: 1))"
                + " face widths between two consecutive",
            "            observations — the \"probably holds two people\" count.",
            "",
            summaryRow(["clip", "createdAt", "frames", "tracks", "promoted", "jumpy"]),
        ]
        for (clip, trackReadings) in zip(clips, readings) {
            lines.append(summaryRow([
                short(clip.id),
                timestampFormatter.string(from: clip.createdAt),
                "\((clip.timeline.maxFrameIndex ?? -1) + 1)",
                "\(trackReadings.count)",
                "\(trackReadings.filter(\.isPromoted).count)",
                "\(trackReadings.filter(\.jumpsLikeTwoPeople).count)",
            ]))
        }
        return lines
    }

    /// Column widths for the per-observation rows, header and data laid out by the same numbers.
    /// G11 added the two identity columns: `pid` (6 — four hex plus a two-space gutter) and `corr` (8,
    /// matching `sim`, the score column it is read against).
    private static let observationColumnWidths = [11, 8, 8, 8, 8, 8, 8, 6, 6, 8]

    private static func observationRow(_ cells: [String]) -> String {
        zip(cells, observationColumnWidths).map { pad($0, $1) }.joined()
    }

    private static func clipBlock(clip: ClipInput, readings: [TrackReading]) -> [String] {
        let frames = (clip.timeline.maxFrameIndex ?? -1) + 1
        var lines = ["CLIP id=\(short(clip.id))"
                     + " createdAt=\(timestampFormatter.string(from: clip.createdAt))"
                     + " frames=\(frames) tracks=\(readings.count)"
                     + " promoted=\(readings.filter(\.isPromoted).count)"
                     + " jumpy=\(readings.filter(\.jumpsLikeTwoPeople).count)"]
        guard !readings.isEmpty else {
            lines.append("  no tracks: Pass 1 found nobody in this clip")
            return lines
        }
        for (reading, track) in zip(readings, clip.timeline.tracks) {
            lines.append("")
            lines.append("  " + trackLine(reading))
            lines.append("  " + observationRow(["frame", "x", "y", "w", "h", "match", "sim", "amb",
                                                "pid", "corr"]))
            // EVERY observation, uncapped. A 305-frame clip is the case this file was written for, and a
            // capped progression cannot show where in the track the identity changed hands — which is the
            // whole measurement. The rows belong to the TRACK line above them until the next TRACK line.
            // G11 added `pid` (who this observation MATCHED, `-` when nobody) and `corr` (its sealed
            // corroboration score, `-` when none was sealed) so a mixed-person track shows the change of
            // hands on the rows themselves.
            for obs in track.observations {
                lines.append("  " + observationRow([
                    "\(obs.frameIndex)",
                    int(obs.rect.minX), int(obs.rect.minY),
                    int(obs.rect.width), int(obs.rect.height),
                    obs.isMatch ? "1" : "0",
                    dec(obs.similarity, decimals: 2),
                    obs.associationAmbiguous ? "1" : "0",
                    obs.personID.map(pid) ?? "-",
                    dec(obs.corroboration, decimals: 2),
                ]))
            }
        }
        return lines
    }

    /// One track's whole reading on one line, `key=value` and whitespace-free apart from the trailing name.
    ///
    /// `name=` IS LAST ON PURPOSE. A person's display name can contain spaces, and every other field on this
    /// line is parseable by splitting on whitespace; putting the one quoted free-text value at the end keeps
    /// it that way — a parser takes the fields it wants and the rest of the line is the name. `qual=`'s
    /// entries are COMMA-joined inside the brackets for exactly that reason: a space in there would split
    /// the one field into two tokens and break every whitespace parser of this line.
    static func trackLine(_ r: TrackReading) -> String {
        let span = (r.firstFrame.map(String.init) ?? "-") + ".." + (r.lastFrame.map(String.init) ?? "-")
        let promote = r.promotingObservation.map { "f\($0.frameIndex)@\(dec($0.similarity, decimals: 2))" }
            ?? "none"
        let jump = r.maxCentroidJump.map { "\(dec($0.faceWidths, decimals: 2))@f\($0.fromFrame)->f\($0.toFrame)" }
            ?? "-"
        let qual = r.qualifyingTally.map { "\(pid($0.personID)):\($0.qualifyingCount)" }
            .joined(separator: ",")
        return "TRACK id=\(short(r.id)) frames=\(span) obs=\(r.observationCount)"
            + " verdict=\(r.verdict.rawValue) editorial=\(r.editorialReveal ? 1 : 0)"
            + " personID=\(r.personID.map(short) ?? "none")"
            + " best=\(dec(r.bestSimilarity, decimals: 2))"
            + " promote=\(promote)"
            + " matched=\(r.matchedObservationCount) ambiguous=\(r.ambiguousObservationCount)"
            + " atBest=\(r.observationsAtBestSimilarity)"
            + " qual=[\(qual)]"
            + " maxJump=\(jump)"
            // G12 — whitespace-free like every field before the name: segments the backfill cut this
            // track into (0 = gate 0 excluded it), and the evidence-less observations it cleared.
            + " segs=\(r.continuitySegments) backfilled=\(r.backfilledObservations)"
            + " name=\"\(r.personName ?? "")\""
    }

    // MARK: - Formatting

    /// THE LOCALE EVERY DECIMAL IN THIS REPORT IS FORMATTED IN: none, i.e. the C locale, so the separator is
    /// a dot on every device. Same fact, same reason and same spelling as `VideoSweepCadenceReport` and
    /// `VideoAssociationProbeReport`: whether a device-locale formatter shows up in the text depends on the
    /// region the host is set to (a default en_US simulator prints a dot either way; this project's own
    /// ZA-region devices print a comma), and a test may not rest on a host setting.
    static let decimalLocale: Locale? = nil

    /// A decimal statistic, or "-" when there is none — an absent value and a value of zero are not the same
    /// fact. `locale` exists only so a test can prove this honours the locale it is given instead of
    /// reaching for the device's.
    static func dec(_ value: Double?, locale: Locale? = VideoIdentityProgressionReport.decimalLocale,
                    decimals: Int = 2) -> String {
        guard let value else { return "-" }
        return String(format: "%.\(decimals)f", locale: locale, value)
    }

    /// A box coordinate as a whole number. Boxes are in the movie's native pixel space, where sub-pixel
    /// precision on a face box carries no information a reader of this file can use.
    private static func int(_ value: CGFloat) -> String {
        String(Int(value.rounded()))
    }

    /// The first 8 hex characters of a UUID — enough to find the item in a log, short enough to keep a line
    /// readable. Pocket ids and person ids are opaque local ids.
    static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)).lowercased() }

    /// The first 4 hex characters of a person id — the observation rows' `pid` column and the `qual=`
    /// tally's key (G11). Half of `short(_:)` because it prints once per observation row: 4 hex still
    /// separates any roster a clip can carry, and the track line's `personID=` holds the 8-hex form to
    /// anchor it.
    static func pid(_ id: UUID) -> String { String(id.uuidString.prefix(4)).lowercased() }

    /// Right-align `text` in a field `width` wide. Over-long values are left intact (the column widens)
    /// rather than truncated — a truncated measurement is a wrong measurement.
    private static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }
}
