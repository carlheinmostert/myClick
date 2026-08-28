import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// G12 — CONTINUITY-GATED BACKFILL, the segmentation rules pinned one barrier at a time.
///
/// THE MECHANISM UNDER TEST (`ContinuityBackfill`, consumed by `VideoTrack.shouldObscure` /
/// `obscuringBox`): on a PROMOTED track, clearance flows from the anchors — observations that render
/// clear on their OWN evidence — to the evidence-less observations around them, wherever the track is
/// geometrically clean; blur holds around risk. A qualifying track's observations are cut into
/// continuity segments at BARRIERS (ambiguity / jump / gap / rival); a segment backfills iff it holds at
/// least `minAnchors` (2) anchors, capped `edgeRunCapFrames` (60) past its outermost anchors.
///
/// Every fixture is hand-built and every expected outcome is stated against the sealed geometry, so a
/// moved dial fails here by name — the barrier that moved — rather than as a smear across the render
/// suites. The end-to-end shapes (the corrected crossing clip, the contiguous edge-cap variant, the
/// Pass-1-sealed corroboration path) live in `VideoClearCorroborationFloorTests`.
final class VideoContinuityBackfillTests: XCTestCase {

    private let personA = UUID()

    /// A 20-wide box at LEFT edge `x` (centre `x + 10`).
    private func at(_ x: CGFloat, width: CGFloat = 20) -> CGRect {
        CGRect(x: x, y: 10, width: width, height: width)
    }

    private func obs(_ frame: Int, sim: Double, match: Bool = false, ambiguous: Bool = false,
                     rect: CGRect? = nil, belowSizeFloor: Bool? = nil) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: rect ?? at(100), isMatch: match,
                              similarity: sim, personID: match ? personA : nil,
                              personName: match ? "Carl" : nil, associationAmbiguous: ambiguous,
                              belowSizeFloor: belowSizeFloor)
    }

    /// An anchor: a qualifying match of the promoted person on that frame.
    private func anchor(_ frame: Int, rect: CGRect? = nil) -> VideoTrackObservation {
        obs(frame, sim: 0.5, match: true, rect: rect)
    }

    /// An evidence-less observation (sub-floor similarity, no corroboration) — a backfill BENEFICIARY
    /// wherever its segment qualifies, blurred otherwise.
    private func el(_ frame: Int, rect: CGRect? = nil) -> VideoTrackObservation {
        obs(frame, sim: 0.1, rect: rect)
    }

    private func keptTrack(_ observations: [VideoTrackObservation]) -> VideoTrack {
        VideoTrack(id: UUID(), observations: observations,
                   personID: personA, personName: "Carl", verdict: .keep)
    }

    private func obscureTrack(_ observations: [VideoTrackObservation]) -> VideoTrack {
        VideoTrack(id: UUID(), observations: observations,
                   personID: nil, personName: nil, verdict: .obscure)
    }

    private func clear(_ timeline: VideoTrackTimeline, _ track: VideoTrack, _ frame: Int) -> Bool {
        !track.shouldObscure(onFrame: frame, backfill: timeline.continuityBackfill())
    }

    // MARK: - The dials

    /// The Carl-approved operating points, pinned by name so a retune is a deliberate act (and, per the
    /// epoch tests, a re-render of every affected clip). Measured brackets on each constant's own doc.
    func test_theDials_holdTheirApprovedValues() {
        XCTAssertEqual(ContinuityBackfill.maxJumpFaceWidths, 0.75)
        XCTAssertEqual(ContinuityBackfill.maxGapFrames, 20)
        XCTAssertEqual(ContinuityBackfill.rivalRadiusWidths, 1.25)
        XCTAssertEqual(ContinuityBackfill.rivalWindowFrames, 15)
        XCTAssertEqual(ContinuityBackfill.rivalMinObservations, 2)
        XCTAssertEqual(ContinuityBackfill.edgeRunCapFrames, 60)
        XCTAssertEqual(ContinuityBackfill.minAnchors, 2)
    }

    /// The jump barrier and the progression report's `maxJump` are the SAME arithmetic — one function,
    /// so the diag and the rule cannot disagree about how a jump is measured.
    func test_jumpArithmetic_isSharedWithTheProgressionReport() {
        let a = el(0, rect: at(100))
        let b = el(1, rect: at(130))   // 30 px over a mean width of 20 = 1.5 face widths
        XCTAssertEqual(ContinuityBackfill.centroidJumpFaceWidths(a, b), 1.5)
        XCTAssertEqual(VideoIdentityProgressionReport.maxCentroidJump([a, b])?.faceWidths, 1.5)
    }

    // MARK: - Gate 0

    /// Unpromoted tracks and editorial reveals get NOTHING from backfill — no segments, no clearance.
    func test_gate0_unpromotedAndEditorialTracksGetNothing() {
        // A keep track WITHOUT a promoted person (the editorial-reveal data shape): two evidence-strong
        // observations either side of an evidence-less one, which WOULD backfill on a promoted track.
        var editorial = VideoTrack(id: UUID(),
                                   observations: [obs(0, sim: 0.5), el(1), obs(2, sim: 0.5)],
                                   personID: nil, personName: nil, verdict: .keep)
        editorial.editorialReveal = true
        // A stranger track of the same shape: obscure verdict, no identity.
        let stranger = obscureTrack([obs(10, sim: 0.5), el(11), obs(12, sim: 0.5)])

        let timeline = VideoTrackTimeline(tracks: [editorial, stranger])
        let backfill = timeline.continuityBackfill()
        XCTAssertNil(backfill.segmentsByTrack[editorial.id], "no segments are even cut for gate-0 tracks")
        XCTAssertNil(backfill.segmentsByTrack[stranger.id])
        XCTAssertFalse(backfill.clears(track: editorial.id, frame: 1))
        XCTAssertFalse(backfill.clears(track: stranger.id, frame: 11))
        // And the stranger still blurs everywhere, exactly as before G12.
        for frame in 10...12 {
            XCTAssertEqual(stranger.obscuringBox(onFrame: frame, backfill: backfill), at(100))
        }
    }

    /// **THE 5ca5d508 SHAPE: the walker's junk scraps enable nothing.** Single-observation obscure scraps
    /// sit as close as a quarter-width to the promoted subject (the probe measured 0.55w on device) —
    /// they must neither receive backfill, nor barrier the subject as rivals (`rivalMinObservations`),
    /// nor of course anchor anything. The subject's dip backfills straight through them; the scraps'
    /// own frames stay blurred.
    func test_walkerScraps_enableNothing_andDoNotBarrierTheSubject() {
        let subject = keptTrack([anchor(0), el(1), anchor(2)])
        let scrapRect = at(105)   // centre 0.25 subject-widths from the subject — inside any radius
        let scrapA = obscureTrack([el(1, rect: scrapRect)])
        let scrapB = obscureTrack([el(2, rect: scrapRect)])
        let timeline = VideoTrackTimeline(tracks: [subject, scrapA, scrapB])
        let backfill = timeline.continuityBackfill()

        XCTAssertTrue(clear(timeline, subject, 1),
                      "one-frame detections cannot be a person who could absorb a track — they must not "
                      + "cut the subject's segment")
        XCTAssertEqual(backfill.rivalBarriers, 0)
        XCTAssertEqual(timeline.clearanceStats().backfilledObservations, 1,
                       "and it is the BACKFILL that carries the dip — the segment qualified")
        XCTAssertFalse(backfill.clears(track: scrapA.id, frame: 1), "and the scraps receive nothing")
        XCTAssertEqual(scrapA.obscuringBox(onFrame: 1, backfill: backfill), scrapRect,
                       "a scrap's own frame blurs exactly as before")
    }

    // MARK: - The ambiguity barrier

    /// An ambiguous observation belongs to no segment, always blurs, and cuts the run on both sides:
    /// the anchors before it cannot vouch for the evidence-less run after it.
    func test_barrier_ambiguity_cutsTheRun_andTheAmbiguousFrameStaysCovered() {
        let cut = keptTrack([anchor(0), anchor(1), obs(2, sim: 0.5, ambiguous: true),
                             el(3), el(4), el(5), anchor(6)])
        let cutTL = VideoTrackTimeline(tracks: [cut])
        XCTAssertFalse(clear(cutTL, cut, 2), "the ambiguous frame itself stays covered, unchanged")
        for frame in 3...5 {
            XCTAssertFalse(clear(cutTL, cut, frame),
                           "frame \(frame): its segment holds ONE anchor (frame 6) — the two before the "
                           + "ambiguity cannot reach across it")
        }
        let stats = cutTL.clearanceStats()
        XCTAssertEqual(stats.ambiguityHolds, 1)
        XCTAssertEqual(stats.segments, 2)

        // The control: the same shape with an ordinary evidence-less frame instead of the ambiguity is
        // ONE three-anchor segment, and the whole run opens up.
        let control = keptTrack([anchor(0), anchor(1), el(2), el(3), el(4), el(5), anchor(6)])
        let controlTL = VideoTrackTimeline(tracks: [control])
        for frame in 2...5 {
            XCTAssertTrue(clear(controlTL, control, frame), "frame \(frame) backfills in the control")
        }
    }

    // MARK: - The jump barrier

    /// The boundary is `> 0.75` face widths per consecutive-observation step: exactly 0.75 is continuous,
    /// a hair over is a barrier — and with the closing anchor barriered away, the run holds only one
    /// anchor and nothing backfills.
    func test_barrier_jump_boundaryAtThreeQuartersOfAFaceWidth() {
        // 15 px over a mean width of 20 = 0.75 exactly: NOT a barrier; one segment, two anchors.
        let continuous = keptTrack([anchor(0), el(1), el(2), el(3), anchor(4, rect: at(115))])
        let continuousTL = VideoTrackTimeline(tracks: [continuous])
        for frame in 1...3 {
            XCTAssertTrue(clear(continuousTL, continuous, frame),
                          "frame \(frame): a 0.75-width step is within continuity — the segment qualifies")
        }
        XCTAssertEqual(continuousTL.clearanceStats().jumpBarriers, 0)

        // 16 px = 0.8 widths: a barrier. The run keeps one anchor, the far anchor is its own segment,
        // and the dip is too long for the bridge (3 frames of daylight) — everything evidence-less blurs.
        let jumped = keptTrack([anchor(0), el(1), el(2), el(3), anchor(4, rect: at(116))])
        let jumpedTL = VideoTrackTimeline(tracks: [jumped])
        for frame in 1...3 {
            XCTAssertFalse(clear(jumpedTL, jumped, frame),
                           "frame \(frame): the box landed somewhere a face cannot have moved — hold blur")
        }
        let stats = jumpedTL.clearanceStats()
        XCTAssertEqual(stats.jumpBarriers, 1)
        XCTAssertEqual(stats.anchorlessSegments, 2)
    }

    // MARK: - The gap barrier

    /// The boundary is `> 20` unobserved frames between consecutive observations: exactly 20 is
    /// continuous (the measured real single-person gap is 19), 21 is a barrier (the device-proven swap
    /// occlusion is 39).
    func test_barrier_gap_boundaryAtTwentyFrames() {
        // Gap of exactly 20 (frames 2...21 unobserved): continuous, two anchors, the dip backfills.
        let continuous = keptTrack([anchor(0), el(1), anchor(22)])
        let continuousTL = VideoTrackTimeline(tracks: [continuous])
        XCTAssertTrue(clear(continuousTL, continuous, 1))
        XCTAssertEqual(continuousTL.clearanceStats().gapBarriers, 0)

        // Gap of 21: a barrier. One anchor per side, no qualifying segment, no bridge across 22 frames
        // of daylight — the dip blurs.
        let gapped = keptTrack([anchor(0), el(1), anchor(23)])
        let gappedTL = VideoTrackTimeline(tracks: [gapped])
        XCTAssertFalse(clear(gappedTL, gapped, 1))
        let stats = gappedTL.clearanceStats()
        XCTAssertEqual(stats.gapBarriers, 1)
        XCTAssertEqual(stats.anchorlessSegments, 2)
    }

    // MARK: - The rival barrier

    /// The radius is normalised by THIS track's box width: the same ~30 px pass is 1.5 widths for a
    /// 20-wide subject (no barrier — Lauren's closest device pass is 1.51w and must ride through) and
    /// under 0.8 widths for a 40-wide subject (a barrier). The evidence-less run is four frames long so
    /// the bridge (2 frames of daylight) cannot mask the verdict — what clears the narrow case is the
    /// BACKFILL, and what blurs the wide case is the RIVAL barrier.
    func test_barrier_rival_radiusIsNormalisedByTheSubjectsWidth() {
        // Narrow subject (w 20, centre x 110); rival centre x 140 → 30 px = 1.5 subject widths: clears.
        let narrow = keptTrack([anchor(0), el(1), el(2), el(3), el(4), anchor(5)])
        let rivalNearNarrow = obscureTrack([el(2, rect: at(130)), el(3, rect: at(130))])
        let narrowTL = VideoTrackTimeline(tracks: [narrow, rivalNearNarrow])
        for frame in 1...4 {
            XCTAssertTrue(clear(narrowTL, narrow, frame),
                          "frame \(frame): 1.5 subject-widths away is outside the radius — the pass must "
                          + "not cost clearance")
        }
        XCTAssertEqual(narrowTL.clearanceStats().rivalBarriers, 0)

        // Wide subject (w 40, centre (120, 30)); the SAME rival geometry → ~31.6 px ≈ 0.79 of THIS
        // subject's width: inside the radius, every pair in window is cut, nothing anchors the run.
        let wideRect = at(100, width: 40)
        let wide = keptTrack([anchor(0, rect: wideRect), el(1, rect: wideRect), el(2, rect: wideRect),
                              el(3, rect: wideRect), el(4, rect: wideRect), anchor(5, rect: wideRect)])
        let rivalNearWide = obscureTrack([el(2, rect: at(140)), el(3, rect: at(140))])
        let wideTL = VideoTrackTimeline(tracks: [wide, rivalNearWide])
        for frame in 1...4 {
            XCTAssertFalse(clear(wideTL, wide, frame),
                           "frame \(frame): the same pass is ~0.79 of THIS subject's width — inside the "
                           + "radius, blur holds")
        }
        XCTAssertGreaterThan(wideTL.clearanceStats().rivalBarriers, 0)
    }

    /// A rival needs `rivalMinObservations` (2) observations; and the search window reaches
    /// `rivalWindowFrames` (15) frames beyond the pair, so a rival that has already left the frame still
    /// barriers the pairs whose window it touches. The four-frame evidence-less run keeps the bridge out
    /// of the verdict, as in the radius test above.
    func test_barrier_rival_needsTwoObservations_andTheWindowReaches() {
        // ONE observation dead-centre on the subject: excluded — a one-frame detection cannot be a
        // person who could absorb a track (the probe's 0.55w walker scraps).
        let subject = keptTrack([anchor(20), el(21), el(22), el(23), el(24), anchor(25)])
        let oneObs = obscureTrack([el(22, rect: at(105))])
        let oneObsTL = VideoTrackTimeline(tracks: [subject, oneObs])
        for frame in 21...24 {
            XCTAssertTrue(clear(oneObsTL, subject, frame),
                          "frame \(frame): a single-observation scrap must not cut the segment")
        }
        XCTAssertEqual(oneObsTL.clearanceStats().rivalBarriers, 0)

        // TWO observations at 11 and 12 — 8 frames BEFORE the subject's first pair, inside its
        // 15-frame window — and within the radius: every pair in reach is barriered and the run blurs.
        let subject2 = keptTrack([anchor(20), el(21), el(22), el(23), el(24), anchor(25)])
        let recentRival = obscureTrack([el(11, rect: at(105)), el(12, rect: at(105))])
        let recentTL = VideoTrackTimeline(tracks: [subject2, recentRival])
        for frame in 21...24 {
            XCTAssertFalse(clear(recentTL, subject2, frame),
                           "frame \(frame): a rival that passed within the window is exactly the absorb "
                           + "risk the barrier holds for")
        }
        XCTAssertGreaterThan(recentTL.clearanceStats().rivalBarriers, 0)
    }

    // MARK: - The anchor rules

    /// A segment backfills only on TWO anchors: one anchor — however strong — carries nothing, and a
    /// zero-anchor run carries nothing.
    func test_minAnchors_oneAnchorQualifiesNothing() {
        let oneAnchor = keptTrack([anchor(0), el(1), el(2)])
        let oneTL = VideoTrackTimeline(tracks: [oneAnchor])
        XCTAssertFalse(clear(oneTL, oneAnchor, 1))
        XCTAssertFalse(clear(oneTL, oneAnchor, 2))
        XCTAssertEqual(oneTL.clearanceStats().anchorlessSegments, 1)

        let twoAnchors = keptTrack([anchor(0), el(1), anchor(2)])
        let twoTL = VideoTrackTimeline(tracks: [twoAnchors])
        XCTAssertTrue(clear(twoTL, twoAnchors, 1), "the same dip under two anchors backfills")
    }

    /// **A BRIDGED OBSERVATION CANNOT ANCHOR.** Two evidence-less observations ride the bridge across a
    /// pair of jump barriers (their flankers are genuine, one frame of daylight each side of them) — they
    /// render CLEAR, but their segment stays ANCHORLESS: rendered clearance is not evidence, and if it
    /// could anchor, alternating patterns would chain segments into exactly the corridor the bridge's
    /// own no-chaining rule exists to prevent.
    func test_bridgedObservation_rendersClear_butCannotAnchorASegment() {
        let track = keptTrack([anchor(0, rect: at(10)),
                               el(1, rect: at(300)), el(2, rect: at(300)),
                               anchor(3, rect: at(10))])
        let timeline = VideoTrackTimeline(tracks: [track])
        XCTAssertTrue(clear(timeline, track, 1), "bridged — two genuine flankers, two frames of daylight")
        XCTAssertTrue(clear(timeline, track, 2))
        let stats = timeline.clearanceStats()
        XCTAssertEqual(stats.bridgeHeldObservations, 2, "carried by the BRIDGE...")
        XCTAssertEqual(stats.backfilledObservations, 0, "...never by a segment they could not anchor")
        XCTAssertEqual(stats.anchorlessSegments, 3,
                       "all three segments are anchorless — the bridged pair bought their own segment "
                       + "no anchor standing")
    }

    // MARK: - The edge cap

    /// Past a segment's FIRST and LAST anchor, backfill extends at most 60 frames — both directions
    /// pinned on one fixture each, with the boundary frame included and the first frame beyond it held.
    func test_edgeCap_boundsBothEdges() {
        // TAIL: anchors at 0 and 1; evidence-less run to frame 75. Cap = 1 + 60 = 61 inclusive.
        let tail = keptTrack([anchor(0), anchor(1), el(15), el(30), el(45), el(61), el(75)])
        let tailTL = VideoTrackTimeline(tracks: [tail])
        for frame in [15, 30, 45, 61] {
            XCTAssertTrue(clear(tailTL, tail, frame), "frame \(frame) is within the cap")
        }
        XCTAssertFalse(clear(tailTL, tail, 75), "frame 75 is 74 past the last anchor — held")
        XCTAssertEqual(tailTL.clearanceStats().edgeCapHeldObservations, 1)

        // HEAD: the mirror — anchors at 70 and 71, run reaching back to frame 5. Cap = 70 - 60 = 10.
        let head = keptTrack([el(5), el(15), el(30), el(45), el(60), anchor(70), anchor(71)])
        let headTL = VideoTrackTimeline(tracks: [head])
        for frame in [15, 30, 45, 60] {
            XCTAssertTrue(clear(headTL, head, frame), "frame \(frame) is within the cap")
        }
        XCTAssertFalse(clear(headTL, head, 5), "frame 5 is 65 before the first anchor — held")
        XCTAssertEqual(headTL.clearanceStats().edgeCapHeldObservations, 1)
    }
}
