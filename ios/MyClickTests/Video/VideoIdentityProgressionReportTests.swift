import XCTest
import CoreGraphics
@testable import MyClick

/// The identity-progression readout: the derived quantities first, then the text they get printed into.
///
/// WHY THE DERIVED QUANTITIES ARE TESTED SEPARATELY FROM THE TEXT. Two of them are the entire reason the file
/// exists, and both are easy to get subtly wrong in a way no reader could catch:
///
///   * `promote=` must be the FIRST matched observation, not the BEST one. First is the frame that promoted
///     the whole track (Pass 1 sets the identity on the first match it sees); best is a different question,
///     answered by `best=` on the same line. A `promote=` that quietly printed the best frame would put the
///     highest score in the file next to a frame index that did not earn it, and the reader would conclude a
///     false accept from a clean association or the other way round.
///   * `maxJump` must be in FACE WIDTHS, not pixels. The same 300 px move is a teleport for a 40 px face and
///     nothing at all for one filling the frame, so an un-normalised number cannot separate "this track holds
///     two people" from "this person walked toward the camera".
final class VideoIdentityProgressionReportTests: XCTestCase {

    private let epoch = Date(timeIntervalSince1970: 1_760_000_000)

    // MARK: - Fixtures

    /// One observation. `x` is the box's LEFT edge and `w` its width, so a caller moving a centre moves both.
    private func obs(_ frame: Int,
                     x: CGFloat = 100, y: CGFloat = 100, w: CGFloat = 100, h: CGFloat = 120,
                     match: Bool = false, sim: Double = 0.12,
                     ambiguous: Bool = false,
                     personID: UUID? = nil, personName: String? = nil,
                     corroboration: Double? = nil) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: CGRect(x: x, y: y, width: w, height: h),
                              isMatch: match, similarity: sim,
                              personID: personID, personName: personName,
                              associationAmbiguous: ambiguous,
                              corroboration: corroboration)
    }

    private func track(_ observations: [VideoTrackObservation],
                       verdict: VideoTrackVerdict = .obscure,
                       personID: UUID? = nil,
                       personName: String? = nil,
                       editorialReveal: Bool? = nil) -> VideoTrack {
        VideoTrack(id: UUID(), observations: observations, personID: personID,
                   personName: personName, verdict: verdict, editorialReveal: editorialReveal)
    }

    private func clip(_ tracks: [VideoTrack], createdAt: Date? = nil) -> VideoIdentityProgressionReport.ClipInput {
        VideoIdentityProgressionReport.ClipInput(id: UUID(), createdAt: createdAt ?? epoch,
                                                timeline: VideoTrackTimeline(tracks: tracks))
    }

    // MARK: - The promoting observation

    /// THE FIELD THE WHOLE FILE IS FOR. Frame 5 matched at 0.49; frame 40 matched at 0.88. The track was
    /// promoted at frame 5 — that is the frame that gave every other frame in the track its verdict — and the
    /// report must say 5, not 40.
    func test_promotingObservation_isTheFirstMatch_notTheBest() {
        let carl = UUID()
        let reading = VideoIdentityProgressionReport.read(track([
            obs(0, sim: 0.11),
            obs(5, match: true, sim: 0.49, personID: carl, personName: "Carl"),
            obs(20, sim: 0.16),
            obs(40, match: true, sim: 0.88, personID: carl, personName: "Carl"),
        ], verdict: .keep, personID: carl, personName: "Carl"))

        XCTAssertEqual(reading.promotingObservation?.frameIndex, 5)
        XCTAssertEqual(reading.promotingObservation?.similarity, 0.49)
        XCTAssertEqual(reading.bestSimilarity, 0.88, "best is a separate field and keeps the best score")
        XCTAssertEqual(reading.matchedObservationCount, 2)
    }

    /// Order comes from the FRAME INDEX, not from the array. The analyser appends in ascending frame order so
    /// the two agree on anything it produced; going by frame index is what stops a re-ordered or hand-built
    /// timeline making this field quietly wrong.
    func test_promotingObservation_goesByFrameIndex_notArrayOrder() {
        let reading = VideoIdentityProgressionReport.read(track([
            obs(40, match: true, sim: 0.88),
            obs(5, match: true, sim: 0.49),
        ]))
        XCTAssertEqual(reading.promotingObservation?.frameIndex, 5)
    }

    /// NO PROMOTION IS NOT A PROMOTION AT ZERO. A track nothing ever matched has no promoting observation at
    /// all, and the line must say so rather than print frame 0 at score 0 — which is a sentence about a frame
    /// that did match, at a score that would be alarming.
    func test_neverPromoted_reportsNoPromotion_ratherThanZero() {
        let reading = VideoIdentityProgressionReport.read(track([
            obs(0, sim: 0.11), obs(1, sim: 0.16), obs(2, sim: 0.31),
        ]))
        XCTAssertNil(reading.promotingObservation)
        XCTAssertFalse(reading.isPromoted)
        XCTAssertEqual(reading.matchedObservationCount, 0)
        XCTAssertTrue(VideoIdentityProgressionReport.trackLine(reading).contains("promote=none"),
                      "the line says none, never f0@0.00")
    }

    /// A track with no observations at all: every span field is absent, and none of them prints as a zero.
    func test_emptyTrack_reportsAbsentSpan_notZeroes() {
        let reading = VideoIdentityProgressionReport.read(track([]))
        XCTAssertNil(reading.firstFrame)
        XCTAssertNil(reading.lastFrame)
        XCTAssertNil(reading.bestSimilarity)
        XCTAssertNil(reading.maxCentroidJump)
        let line = VideoIdentityProgressionReport.trackLine(reading)
        XCTAssertTrue(line.contains("frames=-..-"))
        XCTAssertTrue(line.contains("best=-"))
        XCTAssertTrue(line.contains("maxJump=-"))
    }

    // MARK: - The centroid jump

    /// ONE PERSON. A 100 px face drifting 20 px per frame moves a fifth of its own width, and must stay well
    /// under the two-people line.
    func test_centroidJump_onePersonWalking_staysUnderTheTwoPeopleLine() {
        let reading = VideoIdentityProgressionReport.read(track(
            (0..<10).map { obs($0, x: 100 + CGFloat($0) * 20, w: 100) }))

        XCTAssertEqual(reading.maxCentroidJump?.faceWidths ?? -1, 0.2, accuracy: 0.0001)
        XCTAssertFalse(reading.jumpsLikeTwoPeople)
    }

    /// TWO PEOPLE IN ONE TRACK. The box is on a face at centre x=150 and the next observation puts it on a
    /// different face at x=450: three whole face widths in one step, which no head does.
    func test_centroidJump_twoPeopleInOneTrack_exceedsTheThreshold() {
        let reading = VideoIdentityProgressionReport.read(track([
            obs(10, x: 100, w: 100),   // centre 150
            obs(11, x: 400, w: 100),   // centre 450 — 300 px, mean width 100
        ]))

        XCTAssertEqual(reading.maxCentroidJump?.faceWidths ?? -1, 3.0, accuracy: 0.0001)
        XCTAssertEqual(reading.maxCentroidJump?.fromFrame, 10)
        XCTAssertEqual(reading.maxCentroidJump?.toFrame, 11)
        XCTAssertTrue(reading.jumpsLikeTwoPeople)
        XCTAssertGreaterThan(reading.maxCentroidJump?.faceWidths ?? 0,
                             VideoIdentityProgressionReport.twoPeopleJumpThreshold)
    }

    /// IT IS FACE WIDTHS, NOT PIXELS, and this is the pair that proves it: the same 300 px move, once with a
    /// 100 px face and once with a 600 px one. The first is a teleport, the second is a face filling the frame
    /// turning its head. A pixel measurement would call them identical.
    func test_centroidJump_isNormalisedByFaceWidth_notMeasuredInPixels() {
        let small = VideoIdentityProgressionReport.read(track([
            obs(0, x: 100, w: 100), obs(1, x: 400, w: 100),
        ]))
        let large = VideoIdentityProgressionReport.read(track([
            obs(0, x: 100, w: 600), obs(1, x: 400, w: 600),
        ]))

        XCTAssertEqual(small.maxCentroidJump?.faceWidths ?? -1, 3.0, accuracy: 0.0001)
        XCTAssertEqual(large.maxCentroidJump?.faceWidths ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertTrue(small.jumpsLikeTwoPeople)
        XCTAssertFalse(large.jumpsLikeTwoPeople)
    }

    /// The denominator is the MEAN of the two boxes' widths, not either one of them — a face growing as it
    /// walks toward the camera would otherwise read differently depending on which end was picked.
    func test_centroidJump_dividesByTheMeanOfBothWidths() {
        // centres 150 and 500 (350 px apart); widths 100 and 300, mean 200 -> 1.75
        let reading = VideoIdentityProgressionReport.read(track([
            obs(0, x: 100, w: 100), obs(1, x: 350, w: 300),
        ]))
        XCTAssertEqual(reading.maxCentroidJump?.faceWidths ?? -1, 1.75, accuracy: 0.0001)
    }

    /// The threshold is a strict `>`: a jump landing exactly on the line is not counted, so the count means
    /// "further than one person can move" and not "as far as".
    func test_centroidJump_exactlyAtTheThreshold_isNotCountedAsTwoPeople() {
        let reading = VideoIdentityProgressionReport.read(track([
            obs(0, x: 100, w: 100), obs(1, x: 250, w: 100),   // 150 px / 100 = exactly 1.5
        ]))
        XCTAssertEqual(reading.maxCentroidJump?.faceWidths ?? -1,
                       VideoIdentityProgressionReport.twoPeopleJumpThreshold, accuracy: 0)
        XCTAssertFalse(reading.jumpsLikeTwoPeople)
    }

    /// The LARGEST jump, and it must name the pair it happened on — that frame is where the reader goes to
    /// look at the two boxes.
    func test_centroidJump_reportsTheLargest_andNamesTheFramePair() {
        let reading = VideoIdentityProgressionReport.read(track([
            obs(0, x: 100, w: 100),
            obs(1, x: 120, w: 100),
            obs(7, x: 500, w: 100),   // the big one, across a gap
            obs(8, x: 520, w: 100),
        ]))
        XCTAssertEqual(reading.maxCentroidJump?.faceWidths ?? -1, 3.8, accuracy: 0.0001)
        XCTAssertEqual(reading.maxCentroidJump?.fromFrame, 1)
        XCTAssertEqual(reading.maxCentroidJump?.toFrame, 7)
    }

    /// One observation is no move at all, and "no move to measure" must not print as "did not move".
    func test_centroidJump_singleObservation_isAbsent_notZero() {
        let reading = VideoIdentityProgressionReport.read(track([obs(3)]))
        XCTAssertNil(reading.maxCentroidJump)
        XCTAssertFalse(reading.jumpsLikeTwoPeople)
        XCTAssertTrue(VideoIdentityProgressionReport.trackLine(reading).contains("maxJump=-"))
    }

    /// A degenerate zero-width box has no denominator. The analyser cannot produce one; a diagnostic that
    /// divided by it would print `inf` or `nan` into the file, which reads as a measurement.
    func test_centroidJump_zeroWidthBoxes_areSkipped_notDividedBy() {
        let reading = VideoIdentityProgressionReport.read(track([
            obs(0, x: 100, w: 0), obs(1, x: 400, w: 0),
        ]))
        XCTAssertNil(reading.maxCentroidJump)
    }

    // MARK: - The backtrack-rewrite guard (legacy records)

    /// `atBest=` IS THE GUARD ON `promote=` FOR LEGACY RECORDS, and this is the shape that needs it. Before
    /// A88 made the sealed record append-only, `finalize` rewrote every association-ambiguous observation on
    /// a KEPT track to isMatch with the track's BEST similarity, so a frame that never matched anybody ended
    /// up looking exactly like the promoting one and sitting earlier in the track. Timelines sealed back then
    /// still exist on Light Tables, so the tell must keep working on them: three observations carrying the
    /// identical best score is the signature.
    func test_atBest_countsTheObservationsTiedOnTheBestScore_soARewriteIsVisible() {
        let carl = UUID()
        let reading = VideoIdentityProgressionReport.read(track([
            obs(0, match: true, sim: 0.61, personID: carl, personName: "Carl"),   // backtrack rewrite
            obs(1, match: true, sim: 0.61, personID: carl, personName: "Carl"),   // backtrack rewrite
            obs(2, match: true, sim: 0.61, personID: carl, personName: "Carl"),   // the real match
        ], verdict: .keep, personID: carl, personName: "Carl"))

        XCTAssertEqual(reading.observationsAtBestSimilarity, 3)
        XCTAssertTrue(VideoIdentityProgressionReport.trackLine(reading).contains("atBest=3"))
    }

    /// A track promoted once, on one frame, with no rewrite: exactly one observation carries the best score,
    /// which is what tells the reader `promote=` is the genuine promoting frame.
    func test_atBest_isOneWhenNothingWasRewritten() {
        let reading = VideoIdentityProgressionReport.read(track([
            obs(0, sim: 0.11), obs(1, match: true, sim: 0.52), obs(2, sim: 0.19),
        ]))
        XCTAssertEqual(reading.observationsAtBestSimilarity, 1)
    }

    /// THE WHOLE-FRAME FAIL-CLOSED TRACK, which is not a person. `VideoTrackAnalyser.ingest` mints one when
    /// the detector returns nothing at all: a single observation, a box the size of the frame, and the `-1`
    /// no-score sentinel. It must come out as -1.00 and the file must say what -1.00 means, or a reader takes
    /// it for a measured score.
    func test_wholeFrameFailClosedTrack_printsTheNoScoreSentinel_andTheFileExplainsIt() {
        let text = VideoIdentityProgressionReport.build(clips: [clip([
            track([obs(0, x: 0, y: 0, w: 1080, h: 1920, sim: -1)]),
        ])], generatedAt: epoch, buildNumber: nil)

        XCTAssertTrue(text.contains("best=-1.00 promote=none"))
        XCTAssertTrue(text.contains("A SCORE OF -1.00 IS NOT A SCORE."),
                      "the sentinel is explained in the file, not only in the source")
    }

    /// The ambiguous flags are counted as SEALED. On a legacy record the report does not try to reconstruct
    /// the ones the old `finalize` cleared — it says what the timeline says, and the preamble says why that
    /// reads low on keep tracks sealed before A88 (new seals keep every flag as raised).
    func test_ambiguousCount_isWhatTheTimelineCarries() {
        let reading = VideoIdentityProgressionReport.read(track([
            obs(0, ambiguous: true), obs(1, ambiguous: true), obs(2), obs(3, ambiguous: true),
        ]))
        XCTAssertEqual(reading.ambiguousObservationCount, 3)
    }

    // MARK: - Promotion

    /// Promotion is `personID != nil` — the identity `finalize` wrote onto the track when it decided
    /// `keep` (since A87 at least `minPromotionMatches` matches; since G11 person-scoped — that many
    /// qualifying matches of ONE person, the unique argmax). The
    /// report reads the sealed FACT of promotion, not the rule that produced it, so a hand-built track
    /// with an identity and one observation still reads as promoted here.
    func test_isPromoted_followsTheIdentity_notTheVerdict() {
        XCTAssertTrue(VideoIdentityProgressionReport.read(
            track([obs(0)], verdict: .keep, personID: UUID(), personName: "Carl")).isPromoted)
        XCTAssertFalse(VideoIdentityProgressionReport.read(
            track([obs(0)], verdict: .obscure)).isPromoted)
    }

    /// An editorial Show-anyway reveal is verdict=keep with NO identity: `applyingEditorialReveal` clears
    /// personID and personName on purpose (Stream consent stays hard). It must not be counted as a promotion,
    /// and the line must carry `editorial=1` so a keep track with `promote=none` reads as explained rather
    /// than as a contradiction.
    func test_editorialReveal_isNotAPromotion_andSaysSoOnTheLine() {
        let reading = VideoIdentityProgressionReport.read(
            track([obs(0), obs(1)], verdict: .keep, editorialReveal: true))
        XCTAssertFalse(reading.isPromoted)
        let line = VideoIdentityProgressionReport.trackLine(reading)
        XCTAssertTrue(line.contains("verdict=keep"))
        XCTAssertTrue(line.contains("editorial=1"))
        XCTAssertTrue(line.contains("promote=none"))
    }

    // MARK: - G11: the identity columns and the qualifying tally

    /// **pid AND corr RENDER PER OBSERVATION, `-` WHEN ABSENT.** pid is the first 4 hex of the person the
    /// observation matched; corr is its sealed corroboration at 2dp. A row that matched nobody and sealed
    /// nothing prints `-` in both — absence, never a fake zero.
    func test_report_observationRows_carryPidAndCorr_withDashesForNil() {
        let carl = UUID()
        let hex = String(carl.uuidString.prefix(4)).lowercased()
        let text = VideoIdentityProgressionReport.build(clips: [clip([
            track([obs(0, match: true, sim: 0.52, personID: carl, personName: "Carl",
                       corroboration: 0.52),
                   obs(1, sim: 0.11)],
                  verdict: .keep, personID: carl, personName: "Carl"),
        ])], generatedAt: epoch, buildNumber: nil)

        // pid is right-aligned in 6 (two-space gutter before 4 hex), corr in 8 (matching sim).
        XCTAssertTrue(text.contains("  \(hex)    0.52"),
                      "the matched row names who it matched and its sealed corroboration")
        XCTAssertTrue(text.contains("     -       -"),
                      "the matchless, seal-less row prints '-' in both columns — absence, not zero")
    }

    /// **qual= IS THE PROMOTION ARITHMETIC READ BACK, PER PERSON.** A mixed-person track (two qualifying
    /// matches of P, one of Q) prints P first at 2 and Q at 1, count-descending; a promoted person with NO
    /// qualifying match in the record prints 0 — the identity-without-evidence tell — and a track that
    /// names nobody prints an empty tally rather than dropping the field.
    func test_report_trackLine_carriesThePerPersonQualifyingTally() {
        let p = UUID(), q = UUID()
        let ph = String(p.uuidString.prefix(4)).lowercased()
        let qh = String(q.uuidString.prefix(4)).lowercased()
        let mixed = VideoIdentityProgressionReport.read(track([
            obs(0, match: true, sim: 0.6, personID: p, personName: "P"),
            obs(1, match: true, sim: 0.6, personID: p, personName: "P"),
            obs(2, match: true, sim: 0.6, personID: q, personName: "Q"),
        ], verdict: .keep, personID: p, personName: "P"))
        let mixedLine = VideoIdentityProgressionReport.trackLine(mixed)
        XCTAssertTrue(mixedLine.contains("qual=[\(ph):2,\(qh):1]"),
                      "count-descending, the promoted person first; got: \(mixedLine)")

        let r = UUID()
        let rh = String(r.uuidString.prefix(4)).lowercased()
        let orphaned = VideoIdentityProgressionReport.read(
            track([obs(0, sim: 0.2)], verdict: .keep, personID: r, personName: "R"))
        XCTAssertTrue(VideoIdentityProgressionReport.trackLine(orphaned).contains("qual=[\(rh):0]"),
                      "a promoted person with no qualifying match prints 0 — identity without evidence")

        let nobody = VideoIdentityProgressionReport.read(track([obs(0, sim: 0.2)]))
        XCTAssertTrue(VideoIdentityProgressionReport.trackLine(nobody).contains("qual=[]"),
                      "a track that names nobody keeps the field, empty — the line's shape never varies")
    }

    // MARK: - G12: the continuity columns

    /// **segs= AND backfilled= RIDE THE TRACK LINE, whitespace-free, before name=.** A promoted track cut
    /// by a gap barrier reads segs=2 with its evidence-less between-anchor frame backfilled; an unpromoted
    /// track reads segs=0 backfilled=0 — gate 0 gives the walker's scraps nothing, and the line says so.
    func test_report_trackLine_carriesSegsAndBackfilled() {
        let carl = UUID()
        let promoted = track([
            obs(0, match: true, sim: 0.55, personID: carl, personName: "Carl"),
            obs(1, sim: 0.10),                                   // backfilled: between the two anchors
            obs(2, match: true, sim: 0.55, personID: carl, personName: "Carl"),
            obs(40, sim: 0.07),                                  // gap barrier: its own anchorless segment
        ], verdict: .keep, personID: carl, personName: "Carl")
        let promotedLine = VideoIdentityProgressionReport.trackLine(
            VideoIdentityProgressionReport.read(promoted))
        XCTAssertTrue(promotedLine.contains("segs=2 backfilled=1"), "got: \(promotedLine)")
        XCTAssertTrue(promotedLine.hasSuffix("name=\"Carl\""),
                      "the name stays LAST — the new fields sit before it so whitespace parsing survives")

        let scrap = track([obs(0, sim: 0.11), obs(1, sim: 0.12)])
        let scrapLine = VideoIdentityProgressionReport.trackLine(
            VideoIdentityProgressionReport.read(scrap))
        XCTAssertTrue(scrapLine.contains("segs=0 backfilled=0"),
                      "an unpromoted track gets nothing from backfill, and prints so; got: \(scrapLine)")
    }

    /// The build path reads each clip's tracks against the CLIP timeline's own index, so a rival track in
    /// the same clip suppresses backfill that a track-in-isolation reading would have granted — the
    /// cross-track fact the per-track convenience cannot see.
    func test_report_buildReadsTracksAgainstTheClipsOwnIndex() {
        let carl = UUID()
        let subject = track([
            obs(0, match: true, sim: 0.55, personID: carl, personName: "Carl"),
            obs(1, sim: 0.10),
            obs(2, match: true, sim: 0.55, personID: carl, personName: "Carl"),
        ], verdict: .keep, personID: carl, personName: "Carl")
        // A rival with two observations parked within 1.25 subject-widths (w=100, distance 110) of the
        // subject's centre, inside the window of every pair.
        let rival = track([obs(1, x: 210), obs(2, x: 210)])

        let text = VideoIdentityProgressionReport.build(clips: [clip([subject, rival])],
                                                        generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("segs=3 backfilled=0"),
                      "the rival barrier cuts every pair, so nothing backfills — a reading that only the "
                      + "timeline-scoped index can produce; got a report without it")

        let alone = VideoIdentityProgressionReport.read(subject)
        XCTAssertEqual(alone.backfilledObservations, 1,
                       "the single-track convenience genuinely differs here — the guard that this test "
                       + "is exercising the cross-track path")
    }

    // MARK: - The text

    func test_report_carriesTotals_andTheProductionThreshold() {
        let carl = UUID()
        let text = VideoIdentityProgressionReport.build(clips: [clip([
            track([obs(0, match: true, sim: 0.52, personID: carl)], verdict: .keep, personID: carl,
                  personName: "Carl"),
            track([obs(0, x: 100, w: 100), obs(1, x: 400, w: 100)]),
        ])], generatedAt: epoch, buildNumber: "2417")

        XCTAssertTrue(text.contains("=== myClick track identity progression ==="))
        XCTAssertTrue(text.contains("build 2417"))
        XCTAssertTrue(text.contains("clips with a sealed timeline   1"))
        XCTAssertTrue(text.contains("tracks as sealed on the device 2"))
        XCTAssertTrue(text.contains("tracks promoted to an identity 1"))
        XCTAssertTrue(text.contains("face widths between consecutive observations: 1"))
        XCTAssertTrue(text.contains("Matcher.defaultThreshold (shipped match bar)  0.47"),
                      "the operating point every similarity in the file is read against")
    }

    /// The per-observation progression: one row per observation, with the box as whole numbers, the match
    /// flag, the score to 2dp, the ambiguity flag, and the G11 identity columns (pid, corr).
    func test_report_printsOneRowPerObservation_withTheBoxMatchAndScore() {
        let text = VideoIdentityProgressionReport.build(clips: [clip([
            track([obs(7, x: 120.4, y: 240.6, w: 180.2, h: 210.5, match: true, sim: 0.487, ambiguous: true)]),
        ])], generatedAt: epoch, buildNumber: nil)

        XCTAssertTrue(text.contains("frame       x       y       w       h   match     sim   amb   pid    corr"),
                      "the column header the rows are laid out under")
        // x rounds to 120, y to 241, w to 180, h to 211 (rounded, not truncated); sim to 2dp; this
        // observation names nobody and seals no corroboration, so pid and corr both print `-`.
        XCTAssertTrue(text.contains("7     120     241     180     211       1    0.49     1     -       -"),
                      "one compact row: frame, box, match, score, ambiguity, pid, corr")
    }

    /// The header line is the summary a reader scans before the rows, and every field the diagnosis needs is
    /// on it.
    func test_report_trackLineCarriesEveryDerivedField() {
        let carl = UUID()
        let text = VideoIdentityProgressionReport.build(clips: [clip([
            track([obs(0, x: 100, w: 100, sim: 0.16),
                   obs(1, x: 120, w: 100, match: true, sim: 0.51, personID: carl, personName: "Carl"),
                   obs(2, x: 500, w: 100, sim: 0.16)],
                  verdict: .keep, personID: carl, personName: "Carl"),
        ])], generatedAt: epoch, buildNumber: nil)

        XCTAssertTrue(text.contains("frames=0..2 obs=3 verdict=keep editorial=0"))
        XCTAssertTrue(text.contains("best=0.51 promote=f1@0.51 matched=1 ambiguous=0 atBest=1"))
        XCTAssertTrue(text.contains("maxJump=3.80@f1->f2"))
        XCTAssertTrue(text.contains("name=\"Carl\""), "the name comes from the TRACK, and the file says so")
    }

    /// The name goes LAST on the line so every other field stays parseable by splitting on whitespace — a
    /// display name can contain spaces.
    func test_report_trackLinePutsTheNameLast_soTheRestSplitsOnWhitespace() {
        let carl = UUID()
        let line = VideoIdentityProgressionReport.trackLine(VideoIdentityProgressionReport.read(
            track([obs(0, match: true, sim: 0.55)], verdict: .keep, personID: carl,
                  personName: "Carl Hein")))
        XCTAssertTrue(line.hasSuffix("name=\"Carl Hein\""))
        let fields = line.split(separator: " ").prefix { !$0.hasPrefix("name=") }
        XCTAssertTrue(fields.allSatisfy { !$0.isEmpty })
        XCTAssertTrue(fields.contains("promote=f0@0.55"))
    }

    /// NEWEST LAST. The clip somebody has just shot and come looking for is at the bottom of the file, and
    /// the report sorts by capture time itself rather than trusting the order it was handed.
    func test_report_printsClipsOldestFirst_whateverOrderTheyArriveIn() {
        let newer = clip([track([obs(0)])], createdAt: epoch.addingTimeInterval(600))
        let older = clip([track([obs(0)])], createdAt: epoch)
        let text = VideoIdentityProgressionReport.build(clips: [newer, older],
                                                       generatedAt: epoch, buildNumber: nil)

        let olderLine = text.range(of: "CLIP id=\(VideoIdentityProgressionReport.short(older.id))")
        let newerLine = text.range(of: "CLIP id=\(VideoIdentityProgressionReport.short(newer.id))")
        XCTAssertNotNil(olderLine)
        XCTAssertNotNil(newerLine)
        if let olderLine, let newerLine {
            XCTAssertTrue(olderLine.lowerBound < newerLine.lowerBound, "newest clip last")
        }
    }

    /// THE CLIP THIS TOOL WAS BUILT FOR IS 305 FRAMES AND 10 TRACKS, and it must come out readable rather
    /// than truncated — a capped progression cannot show where in a track the identity changed hands, which
    /// is the entire measurement. Every observation gets its row.
    func test_report_printsEveryObservationOfALongClip_uncapped() {
        let tracks = (0..<10).map { t in
            track((0..<305).map { obs($0, x: 100 + CGFloat(t) * 30, w: 100) })
        }
        let text = VideoIdentityProgressionReport.build(clips: [clip(tracks)],
                                                       generatedAt: epoch, buildNumber: nil)

        XCTAssertTrue(text.contains("frames=305 tracks=10"))
        XCTAssertFalse(text.lowercased().contains("... and"), "nothing in this file is elided")
        // 3050 observation rows + 10 track lines + 10 column headers, plus the prose above them.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertGreaterThan(lines.count, 3050 + 20)
        XCTAssertEqual(text.components(separatedBy: "TRACK id=").count - 1, 10)
    }

    /// An empty pocket says so in words. A file that printed totals of zero under a heading and nothing else
    /// reads as "no faces, all clean" — which is the one thing it must not be mistaken for.
    func test_report_noClips_saysThereWasNothingToRead() {
        let text = VideoIdentityProgressionReport.build(clips: [], generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("No clip in the pocket carries a sealed Pass-1 timeline"))
        XCTAssertTrue(text.contains("clips with a sealed timeline   0"))
    }

    /// A clip Pass 1 found nobody in is a real state, and it is not the same as a clip that was never read.
    func test_report_clipWithNoTracks_saysPassOneFoundNobody() {
        let text = VideoIdentityProgressionReport.build(clips: [clip([])],
                                                       generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("no tracks: Pass 1 found nobody in this clip"))
    }

    /// The preamble is load-bearing: it is what stops the reader concluding the matcher is broken from a
    /// marker that says `Carl (0.16)`. Both halves of that sentence, and the field that separates the two
    /// causes, have to be in the file itself — nobody reads a Swift header while holding a phone.
    func test_report_preambleExplainsWhereTheNameAndTheScoreComeFrom() {
        let text = VideoIdentityProgressionReport.build(clips: [clip([track([obs(0)])])],
                                                        generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("THE NAME ON A MARKER COMES FROM THE TRACK. THE SCORE COMES FROM ONE OBSERVATION."))
        XCTAssertTrue(text.contains("ASSOCIATION ERROR"))
        XCTAssertTrue(text.contains("FALSE ACCEPT"))
        XCTAssertTrue(text.contains("READ `promote=` FIRST"))
        XCTAssertTrue(text.contains("THE QUICKEST FIRST CUT IS TO COUNT THE TRACKS CARRYING THE NAME."),
                      "the one-line reading that separates the two causes without opening a single track")
        XCTAssertTrue(text.contains("FINDING THE NUMBER YOU SAW ON SCREEN."),
                      "the marker's score is a specific row in this file, and the file says which")
    }

    /// Every decimal in the file is C-locale formatted, so a ZA-region device does not print commas into the
    /// machine-readable half. The parameter exists only so this can be proved without changing the host.
    func test_dec_honoursTheLocaleItIsGiven_andDefaultsToTheCLocale() {
        XCTAssertEqual(VideoIdentityProgressionReport.dec(1.5, decimals: 2), "1.50")
        XCTAssertEqual(VideoIdentityProgressionReport.dec(1.5, locale: Locale(identifier: "af_ZA"),
                                                         decimals: 2), "1,50")
        XCTAssertNil(VideoIdentityProgressionReport.decimalLocale)
        XCTAssertEqual(VideoIdentityProgressionReport.dec(nil), "-")
    }
}
