import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// The association-metric probe (A83) — the offline harness that re-runs Pass-1 association over sealed
/// timelines under rules we have not shipped.
///
/// THE PROBE IS ONLY WORTH ANYTHING IF ITS CONTROL IS FAITHFUL, so most of this file is about that. The
/// control is a deliberate COPY of `VideoTrackAnalyser`'s association rule (see the probe's header for why a
/// shared function would have been the wrong call), and a copy is only safe while something proves it is
/// still a copy. That something is here: several tests drive the REAL `VideoTrackAnalyser` over scripted
/// detections and assert the probe reproduces the partition it produced, observation for observation. If
/// production association ever changes, those tests fail — which is the entire point of writing them this
/// way rather than trusting the duplication.
///
/// THE OTHER HALF IS A SYNTHETIC CLIP, AND IT PROVES LESS THAN AN EARLIER DRAFT OF THIS FILE CLAIMED.
/// `test_walkFixture_realAnalyserCutsOnePersonIntoSixTracks` drives production code over one person walking
/// toward the camera and watches it produce six tracks, reproducing device clip `2a1dcc0b`'s partition
/// exactly. That much is solid. What it CANNOT do is settle whether the cause is the metric or the region:
/// the device baseline records frames and face widths but no box CENTRES, so the fixture's lateral motion is
/// a free parameter, and `test_walkFixture_theScaleNormalisedAnswerIsNotDeterminedByTheBaseline` pins the
/// consequence — a lateral step 16% away from the shipped one reproduces the same six-track baseline while
/// turning the scale-normalised gate from the best rule in the file into the worst. Worse for the original
/// argument, `test_walkFixture_everyBreakIsATranslationBreakNotAScaleCeilingBreak` shows the fixture's own
/// six fragments are caused by translation and not by the `1/k^2` ceiling at all.
///
/// So this file guards the HARNESS. The question the harness exists to answer is answered by running the
/// probe over real sealed timelines on the phone, not by any fixture in here.
final class VideoAssociationProbeTests: XCTestCase {

    private let control = VideoAssociationProbe.Rule.iou(threshold: VideoTrackAnalyser.continueIoU)

    // MARK: - Harness

    private func solid(_ w: Int = 64, _ h: Int = 64) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    /// A stranger detection. Almost every fixture here uses strangers, and deliberately: `finalize`
    /// backtrack-clears `associationAmbiguous` on a track it decides to KEEP, so a fixture with a recognised
    /// face would erase the very flags the crossing test reads back.
    ///
    /// THAT CHOICE HAS A COST AND IT IS NOT FREE TO IGNORE: on a stranger-only fixture the `keep` branch of
    /// `finalize` never runs, so no test built on this helper exercises the promote-on-single-match and
    /// backtrack-clear behaviour the crossing test's own prose is about. The one test that does is
    /// `test_marginAmbiguousDivergesFromTheSealedFlagsOnceATrackIsRecognised`, which uses `recognised` below
    /// and pins the direction that divergence takes on real device data.
    private func stranger(_ rect: CGRect) -> RecognizedFace {
        RecognizedFace(rect: rect, isMatch: false, personName: nil, similarity: 0.1, personID: nil)
    }

    /// A recognised detection, for the one fixture that has to drive `finalize`'s KEEP branch.
    private func recognised(_ rect: CGRect, person: UUID) -> RecognizedFace {
        RecognizedFace(rect: rect, isMatch: true, personName: "Fixture", similarity: 0.9, personID: person)
    }

    /// Run the REAL `VideoTrackAnalyser` over a script of per-frame detections and return what it sealed.
    /// `nil` in the script is a detector failure (the fail-closed whole-frame branch).
    private func sealTimeline(_ script: [[CGRect]?], frameSize: CGSize = CGSize(width: 1920, height: 1080))
        -> VideoTrackTimeline {
        seal(script.map { $0?.map(stranger) }, frameSize: frameSize)
    }

    /// The same, over faces the caller has already built — the seam the recognised-face fixture needs.
    private func seal(_ script: [[RecognizedFace]?],
                      frameSize: CGSize = CGSize(width: 1920, height: 1080)) -> VideoTrackTimeline {
        let recognizer = ProbeScriptedRecognizer(frames: script)
        var analyser = VideoTrackAnalyser(recognizer: recognizer)
        let image = solid(Int(frameSize.width), Int(frameSize.height))
        for _ in script { analyser.ingest(frame: image, roster: []) }
        return analyser.finalize()
    }

    private func replay(_ timeline: VideoTrackTimeline, _ rule: VideoAssociationProbe.Rule)
        -> VideoAssociationProbe.ClipResult {
        VideoAssociationProbe.replay(timeline, clipID: UUID(), rule: rule)
    }

    // MARK: - The 1/k^2 bound

    /// **THE ARITHMETIC THE WHOLE OF A70 RESTS ON.** For any two boxes IoU <= min(area)/max(area), so under a
    /// pure linear scale change of factor k the best IoU obtainable — perfectly concentric, perfectly centred,
    /// no translation at all — is exactly `1/k^2`. At `continueIoU = 0.3` that puts a hard ceiling on growth
    /// at `1/sqrt(0.3) = 1.826x` linear, past which association is IMPOSSIBLE however good the aim.
    ///
    /// This is what makes the finding a claim about the METRIC rather than about the region: nothing in the
    /// argument mentions what the box is drawn around, so drawing it around a body instead of a face moves
    /// the bound not at all.
    func test_iouBound_isExactlyOneOverKSquaredForConcentricBoxes() {
        for k in [1.25, 1.5, 1.826, 2.0, 2.5] {
            let side = 100.0
            let inner = CGRect(x: 500 - side / 2, y: 500 - side / 2, width: side, height: side)
            let outer = CGRect(x: 500 - side * k / 2, y: 500 - side * k / 2,
                               width: side * k, height: side * k)
            XCTAssertEqual(BoxMerging.iou(inner, outer), 1 / (k * k), accuracy: 1e-9,
                           "concentric boxes at \(k)x linear must score exactly 1/k^2")
        }
    }

    /// The bound applied at today's threshold: 2.0x concentric growth CANNOT associate; 1.5x CAN.
    func test_iouAt0_3_refuses2xGrowth_acceptsOneAndAHalf() {
        let base = CGRect(x: 450, y: 450, width: 100, height: 100)
        func concentric(_ k: Double) -> CGRect {
            CGRect(x: 500 - 100 * k / 2, y: 500 - 100 * k / 2, width: 100 * k, height: 100 * k)
        }
        XCTAssertNil(VideoAssociationProbe.iouCost(detection: concentric(2.0), lastRect: base,
                                                  threshold: VideoTrackAnalyser.continueIoU),
                     "2.0x is 1/4 = 0.25 IoU at best, below the 0.3 gate — association is impossible")
        XCTAssertNotNil(VideoAssociationProbe.iouCost(detection: concentric(1.5), lastRect: base,
                                                     threshold: VideoTrackAnalyser.continueIoU),
                        "1.5x is 1/2.25 = 0.44 IoU concentric, comfortably over the gate")
    }

    // MARK: - The measured walk

    /// Device baseline clip `2a1dcc0b` rebuilt from its physics: ONE person walking toward the camera over
    /// frames 17..36, cut into SIX tracks with first-observed face widths 38, 66, 107, 223, 276 and 386 px.
    ///
    /// **WHAT IS MEASURED AND WHAT IS INVENTED — READ THIS BEFORE QUOTING ANY NUMBER OFF THIS FIXTURE.** The
    /// measurement is six (frame, first-observed width) pairs and nothing else. The sealed timelines that
    /// produced the baseline stayed on the phone; the pulled summary carries frames, observation counts and
    /// first-observed WIDTHS — no box CENTRES. So the widths are data and the entire lateral motion is
    /// invented, along with the within-segment growth rate.
    ///
    /// The invention is a pinhole camera: a face of fixed real size at distance z projects to a width
    /// proportional to 1/z, so walking toward the lens grows the box geometrically — `segmentGrowth` within a
    /// segment, stepping to the next measured anchor at each boundary. The SAME 1/z factor scales lateral
    /// displacement, so the centre carries two terms: a PINHOLE term proportional to the current apparent
    /// size (the person walks a line that is not the optical axis, so the closer they get the further
    /// off-centre they project) and a WALK term adding a constant world step per frame, which in pixels is
    /// again proportional to the current apparent size.
    ///
    /// **THE THREE CONSTANTS WERE FITTED, AND FITTING THEM DECIDED THE ANSWER THE FIXTURE GIVES.** They were
    /// chosen among parameter sets that reproduce the measured break pattern — IoU falling below 0.3 at
    /// exactly frames 22, 27, 33, 34 and 35 and nowhere else — by minimising how UNPREDICTABLE the motion is.
    /// That objective is the same quantity the scale-normalised gate measures, so a gate tuned to pass it was
    /// never at risk of failing. Three measured facts, each pinned by a test below:
    ///
    ///   * WITH THE LATERAL TERMS ZEROED, THE MEASURED WIDTHS FRAGMENT NOTHING. Pure concentric growth at the
    ///     baseline's own scale ratios (k = 1.36, 1.33, 1.63, 1.24, 1.40 at the five boundaries, every one
    ///     under the 1.826x ceiling) scores IoU 0.54, 0.56, 0.38, 0.65 and 0.51 — all above the 0.30 gate —
    ///     and today's rule holds the whole clip as ONE track. Every fragment in this fixture is manufactured
    ///     by the invented lateral drift, not by the `1/k^2` ceiling.
    ///     (`test_walkFixture_everyBreakIsATranslationBreakNotAScaleCeilingBreak`)
    ///   * THE LATERAL STEP SITS IN A SLIVER. `lateralStep` reproduces the measured six-track partition
    ///     anywhere in [0.352, 0.501]; the scale-normalised gate answers ONE track below 0.4615 and TWENTY
    ///     above it. The shipped 0.43 is 7% under that cliff.
    ///     (`test_walkFixture_theScaleNormalisedAnswerIsNotDeterminedByTheBaseline`)
    ///   * OTHER BASELINE-FAITHFUL SETTINGS ANSWER DIFFERENTLY AGAIN: `segmentGrowth` 1.02 gives 4 tracks,
    ///     1.00 gives 5, and (offAxis 2.40, lateralStep 0) gives 5. Six parameter sets reproduce the measured
    ///     IoU partition exactly and the scale-normalised answer across them is 1, 4, 5, 6 or 20.
    ///
    /// The residuals show why it is that delicate: the intra-segment step is a CONSTANT `dx/w` of 0.4685 at
    /// every non-break frame (IoU exactly 0.3600 against a 0.30 gate), and the worst scale-normalised
    /// centroid residual is 0.4687 predicted-face-widths against the 0.5 tolerance the tests assert — a 6%
    /// margin on both.
    ///
    /// **SO USE IT AS A HARNESS FIXTURE, NEVER AS EVIDENCE.** It is a real multi-track clip that production
    /// association really does cut six ways, which is exactly what the control-fidelity tests need. It is not
    /// a measurement of what the metric does to a real person, and the device probe run is.
    private enum Walk {
        /// (first frame, first-observed width) per measured track, from the device baseline. THE DATA.
        static let anchors: [(frame: Int, width: Double)] =
            [(17, 38), (23, 66), (28, 107), (34, 223), (35, 276), (36, 386)]
        static let lastFrame = 36
        /// Per-frame apparent growth WITHIN one measured segment. FITTED — the baseline records a width only
        /// at each track's FIRST frame, so nothing measures how the box grew between anchors.
        static let segmentGrowth = 1.05
        /// Pinhole term: lateral offset as a multiple of the current apparent size. FITTED, UNMEASURED.
        static let offAxis = 0.77
        /// Walk term: per-frame lateral step as a fraction of the current apparent size. FITTED, UNMEASURED,
        /// and the single most consequential number in this file — see the type's header.
        static let lateralStep = 0.43
        static let principalX = 120.0
        static let centreY = 540.0
        /// Frames where IoU@0.3 must fall below the gate — the six measured tracks' five boundaries, plus the
        /// two single-frame boundaries at the end.
        static let breaks: Set<Int> = [22, 27, 33, 34, 35]

        /// Face width at every frame of the walk. `growth` is a parameter, not a constant read, so a test can
        /// ablate it without a second copy of the geometry.
        static func widths(growth: Double = segmentGrowth) -> [Int: Double] {
            var w: [Int: Double] = [:]
            for (i, anchor) in anchors.enumerated() {
                let end = i + 1 < anchors.count ? anchors[i + 1].frame - 1 : lastFrame
                for f in anchor.frame...end {
                    w[f] = anchor.width * pow(growth, Double(f - anchor.frame))
                }
            }
            return w
        }

        /// The detection box at every frame, in native movie pixels. Square, because a face box is close
        /// enough to square that giving it an aspect ratio would add a constant the fixture does not need.
        ///
        /// ALL THREE FITTED CONSTANTS ARE PARAMETERS defaulting to the shipped values, so the tests that
        /// measure how much the fixture's conclusion depends on them perturb THIS geometry rather than
        /// reimplementing it — a sensitivity test written against a copy would stop tracking the fixture the
        /// first time either changed.
        static func boxes(growth: Double = segmentGrowth,
                          offAxis: Double = Walk.offAxis,
                          lateralStep: Double = Walk.lateralStep) -> [Int: CGRect] {
            let w = widths(growth: growth)
            var boxes: [Int: CGRect] = [:]
            var walked = 0.0
            for f in anchors[0].frame...lastFrame {
                let size = w[f]!
                let cx = principalX + offAxis * size + walked
                boxes[f] = CGRect(x: cx - size / 2, y: centreY - size / 2, width: size, height: size)
                walked += lateralStep * size
            }
            return boxes
        }

        /// The whole clip as a detection script: nothing until frame 17, then exactly one detection a frame.
        static func script(growth: Double = segmentGrowth,
                           offAxis: Double = Walk.offAxis,
                           lateralStep: Double = Walk.lateralStep) -> [[CGRect]?] {
            let boxes = boxes(growth: growth, offAxis: offAxis, lateralStep: lateralStep)
            return (0...lastFrame).map { frame -> [CGRect]? in
                guard let box = boxes[frame] else { return [] }
                return [box]
            }
        }
    }

    /// The fixture is only worth anything if it breaks on the frames the real clip broke on. Checked directly
    /// on `BoxMerging.iou` before any of it is used, so a fixture that quietly stopped reproducing the defect
    /// fails HERE with a clear reason rather than three tests later with a confusing one.
    ///
    /// IT BREAKS THERE BECAUSE IT WAS FITTED TO, which is fine for a fixture and fatal for an argument. The
    /// frames are measured; the geometry that lands on them is not. See the `Walk` header.
    func test_walkFixture_breaksIoUAtExactlyTheMeasuredBoundaries() {
        let boxes = Walk.boxes()
        for f in 17..<Walk.lastFrame {
            let overlap = BoxMerging.iou(boxes[f]!, boxes[f + 1]!)
            if Walk.breaks.contains(f) {
                XCTAssertLessThan(overlap, VideoTrackAnalyser.continueIoU,
                                  "frame \(f)->\(f + 1) must break association")
            } else {
                XCTAssertGreaterThanOrEqual(overlap, VideoTrackAnalyser.continueIoU,
                                            "frame \(f)->\(f + 1) must hold together")
            }
        }
    }

    /// **THE DEFECT, REPRODUCED IN PRODUCTION CODE.** One person, one detection per frame, twenty
    /// consecutive frames — and the real `VideoTrackAnalyser` returns SIX tracks whose observation counts and
    /// handoff shape match the device baseline clip exactly: 6, 6, 5, 1, 1, 1 observations, five handoffs,
    /// every one of them zero-gap, three single-observation tracks.
    ///
    /// PROTOCOL §8.15 gives one keep-or-obscure verdict per TRACK, so this is one human collecting six
    /// independent verdicts and able to come out blurred in one fragment and clear in the next.
    func test_walkFixture_realAnalyserCutsOnePersonIntoSixTracks() {
        let timeline = sealTimeline(Walk.script())
        XCTAssertEqual(timeline.tracks.count, 6, "one person must come out as six tracks on today's rule")

        let stats = timeline.missedFrameStats()
        XCTAssertEqual(stats.observationCounts, [1, 1, 1, 5, 6, 6])
        XCTAssertEqual(stats.singleObservationTracks, 3)
        XCTAssertEqual(stats.handoffCount, 5)
        XCTAssertEqual(stats.zeroGapHandoffs, 5, "every successor began the very frame after its predecessor")
    }

    /// The SAME detections, re-associated by a gate that predicts the track forward and measures the residual
    /// in units of the face's own size, come out as ONE track. Nothing about the input changed — same boxes,
    /// same frames, same clip. Only the metric changed.
    ///
    /// **THIS IS A PROPERTY OF THE FIXTURE, NOT A FINDING ABOUT THE CLIP, and an earlier draft of this file
    /// presented it as the latter.** It read "the fragmentation is caused by IoU's `1/k^2` ceiling under
    /// scale change, so replacing the face box with a body mask while keeping IoU would not have fixed these
    /// frames". Both halves are wrong here: `test_walkFixture_everyBreakIsATranslationBreakNotAScaleCeilingBreak`
    /// shows every break in this fixture is a TRANSLATION break — a bigger box, which is what a body mask is,
    /// has a smaller displacement measured in its own widths and would have softened exactly these frames —
    /// and `test_walkFixture_theScaleNormalisedAnswerIsNotDeterminedByTheBaseline` shows this one-track
    /// answer flips to twenty under a lateral step the device baseline permits just as well.
    ///
    /// What it still earns: the gate does hold a twenty-frame growing-face clip together where IoU@0.3 cuts
    /// it six ways, and it does so without contesting a single detection. That is worth having as a
    /// regression on the rule's implementation. It is not worth quoting as evidence about A70.
    ///
    /// The parameters are grid points from the report's own sweep: `centroidTolerance` 0.5 against this
    /// fixture's worst centroid residual of 0.4687, `scaleBand` 2.0 against its worst scale residual of
    /// 1.555x. Note how little room the first of those leaves.
    func test_walkFixture_scaleNormalisedGate_holdsThisFixtureAsOneTrack() {
        let timeline = sealTimeline(Walk.script())
        let result = replay(timeline, .scaleNormalised(centroidTolerance: 0.5, scaleBand: 2.0))

        XCTAssertEqual(result.stats.trackCount, 1, "one person must come out as ONE track")
        XCTAssertEqual(result.stats.observationCounts, [20], "all twenty detections on that single track")
        XCTAssertEqual(result.stats.handoffCount, 0, "one track has nothing to hand off to")
        XCTAssertEqual(result.contestedDetections, 0,
                       "with one person in shot no detection should ever have had a choice of track")
        XCTAssertNil(result.marginAmbiguousDetections,
                     "the near-tie margin is an IoU quantity and must read as UNMEASURED here, not as zero")
    }

    /// **THE FIXTURE'S SIX FRAGMENTS ARE TRANSLATION FAILURES, NOT SCALE-CEILING FAILURES.**
    ///
    /// The `1/k^2` bound is a real theorem and this file proves it twice over, but it does not BIND here.
    /// Take the fixture's own boxes, zero the two lateral terms, and leave the measured widths exactly as
    /// they are: every one of the five break boundaries is a scale ratio under the 1.826x ceiling, every one
    /// scores well above the 0.30 gate under perfect concentric aim, and the real analyser holds all twenty
    /// frames as ONE track.
    ///
    /// So the geometry that cuts this person up is the invented lateral drift — 0.469 face-widths per frame,
    /// and 0.917 at the frame-33 boundary. That matters for the expensive half of A70 in the opposite
    /// direction from the original claim: a body mask is a LARGER box, so the same world displacement is a
    /// SMALLER fraction of it, and swapping the region while keeping IoU would have softened these breaks
    /// rather than leaving them untouched.
    func test_walkFixture_everyBreakIsATranslationBreakNotAScaleCeilingBreak() {
        let concentric = Walk.boxes(offAxis: 0, lateralStep: 0)
        let ceiling = 1 / VideoTrackAnalyser.continueIoU.squareRoot()   // 1.826x linear

        for f in Walk.breaks.sorted() {
            let k = Double(concentric[f + 1]!.width / concentric[f]!.width)
            XCTAssertLessThan(k, ceiling,
                              "frame \(f)->\(f + 1) grows \(k)x, which the 1/k^2 ceiling does not forbid")
            // With the lateral terms gone the boxes are concentric, so IoU is exactly the ceiling 1/k^2.
            XCTAssertEqual(BoxMerging.iou(concentric[f]!, concentric[f + 1]!), 1 / (k * k), accuracy: 1e-9)
            XCTAssertGreaterThan(BoxMerging.iou(concentric[f]!, concentric[f + 1]!),
                                 VideoTrackAnalyser.continueIoU,
                                 "frame \(f)->\(f + 1) clears the gate on scale alone")
        }

        let timeline = sealTimeline(Walk.script(offAxis: 0, lateralStep: 0))
        XCTAssertEqual(timeline.tracks.count, 1,
                       "the MEASURED widths alone fragment nothing — today's rule holds the whole clip")
        XCTAssertEqual(timeline.missedFrameStats().observationCounts, [20])
    }

    /// **THE DEVICE BASELINE DOES NOT DETERMINE THE SCALE-NORMALISED ANSWER, AND THIS IS WHAT SAYS SO.**
    ///
    /// The baseline for clip `2a1dcc0b` records frames and first-observed widths. It records no box centres,
    /// so `Walk.lateralStep` is free. Move it from the shipped 0.43 to 0.50 — still inside the [0.352, 0.501]
    /// window where the fixture reproduces the measured six-track partition observation for observation — and
    /// the fixture is just as faithful to the measurement while the scale-normalised gate goes from the best
    /// rule in the report to twenty tracks over twenty frames, one per frame, far worse than the rule it is
    /// proposed to replace.
    ///
    /// THE POINT IS NOT THAT 0.50 IS RIGHT. Nothing measured says either value is. The point is that the
    /// measurement cannot tell them apart, so no conclusion about the metric may be drawn from this fixture,
    /// and this test is here so that anyone tempted to draw one trips over the arithmetic first.
    func test_walkFixture_theScaleNormalisedAnswerIsNotDeterminedByTheBaseline() {
        let shipped = sealTimeline(Walk.script())
        let alternative = sealTimeline(Walk.script(lateralStep: 0.50))

        // BOTH reproduce the device baseline exactly: six tracks, 6/5/6/1/1/1 observations, five zero-gap
        // handoffs, three single-observation tracks.
        for (name, timeline) in [("shipped", shipped), ("lateralStep 0.50", alternative)] {
            let stats = timeline.missedFrameStats()
            XCTAssertEqual(timeline.tracks.count, 6, "\(name) must reproduce the measured track count")
            XCTAssertEqual(stats.observationCounts, [1, 1, 1, 5, 6, 6], "\(name)")
            XCTAssertEqual(stats.singleObservationTracks, 3, "\(name)")
            XCTAssertEqual(stats.handoffCount, 5, "\(name)")
            XCTAssertEqual(stats.zeroGapHandoffs, 5, "\(name)")
        }

        // The rule the report is built to recommend answers the two completely differently.
        let gate = VideoAssociationProbe.Rule.scaleNormalised(centroidTolerance: 0.5, scaleBand: 2.0)
        XCTAssertEqual(replay(shipped, gate).stats.trackCount, 1)
        XCTAssertEqual(replay(alternative, gate).stats.trackCount, 20,
                       "the same measurement, a lateral step it permits just as well, and the gate now mints "
                       + "a track per frame")
    }

    /// The scale band has to EXCEED the growth in the clip it is run over, and this pins the number rather
    /// than leaving it to taste. This fixture's worst single-frame scale residual after prediction is 1.555x,
    /// so a band of 1.5 is below it and the same gate that holds the fixture together at 2.0 still fragments
    /// it at 1.5.
    ///
    /// It is also the reason the sweep runs a band BELOW the `1.83x` IoU ceiling at all: it shows the
    /// scale-normalised rule is not simply "IoU with a looser threshold". At 1.5 it is STRICTER on size than
    /// today's rule and still holds more of this fixture together, because it gates on the residual after
    /// prediction instead of on raw overlap.
    ///
    /// SCOPED TO THE FIXTURE, like everything else built on `Walk`: 1.555x is a property of an invented
    /// growth curve between measured anchors, not a measurement. It says the band is a live dial worth
    /// sweeping, which is all the report claims for it.
    func test_walkFixture_scaleBandBelowMeasuredGrowth_stillFragments() {
        let timeline = sealTimeline(Walk.script())
        let tight = replay(timeline, .scaleNormalised(centroidTolerance: 0.5, scaleBand: 1.5))
        XCTAssertGreaterThan(tight.stats.trackCount, 1,
                             "a band under the measured growth cannot hold the walk together")
        XCTAssertLessThan(tight.stats.trackCount, 6,
                          "but it should still beat IoU@0.3, which splits the same frames six ways")
    }

    // MARK: - Control fidelity (the differential tests)

    /// **THE GUARD ON THE DUPLICATION.** The probe pins a COPY of production's association rule; this drives
    /// the REAL analyser and asserts the copy reproduces its partition observation for observation. It is
    /// what makes the copy safe: production drifting away from it fails here rather than passing quietly and
    /// silently invalidating every measurement the probe has ever produced.
    func test_control_reproducesRealAnalyserPartition_onTheWalk() {
        let timeline = sealTimeline(Walk.script())
        let result = replay(timeline, control)

        XCTAssertTrue(result.matchesSealedPartition,
                      "the control must reproduce the sealed partition exactly")
        XCTAssertEqual(result.stats.trackCount, timeline.tracks.count)
        XCTAssertEqual(result.partition, VideoAssociationProbe.sealedPartition(timeline))
        XCTAssertGreaterThan(timeline.tracks.count, 1, "guard against a vacuous pass on a one-track clip")
    }

    /// Two people crossing — several tracks alive at once, detections contested, and an expiry-free clip.
    func test_control_reproducesRealAnalyserPartition_onACrossing() {
        let timeline = sealTimeline(Crossing.script())
        let result = replay(timeline, control)
        XCTAssertTrue(result.matchesSealedPartition)
        XCTAssertEqual(result.stats.trackCount, 2)
    }

    /// A detector failure mid-clip. Pass 1 mints a synthetic WHOLE-FRAME track and runs no association on
    /// that frame at all, and the probe has to replay it the same way — a whole-frame box let loose in the
    /// candidate list would otherwise swallow, or be swallowed by, a real track.
    func test_control_reproducesRealAnalyserPartition_acrossAFailClosedFrame() {
        let a = CGRect(x: 300, y: 300, width: 80, height: 80)
        let b = CGRect(x: 312, y: 306, width: 80, height: 80)
        let c = CGRect(x: 324, y: 312, width: 80, height: 80)
        let timeline = sealTimeline([[a], [b], nil, [c]])
        let result = replay(timeline, control)

        XCTAssertTrue(result.matchesSealedPartition)
        XCTAssertEqual(result.failClosedFrameConflicts, 0,
                       "the fail-closed frame must carry that one synthetic observation and nothing else")
        XCTAssertEqual(timeline.tracks.count, 2, "the real face track plus the synthetic whole-frame one")
    }

    /// The expiry horizon, and the asymmetry that goes with it: past `trackExpiryFrames` a track can still
    /// WIN a detection but can no longer be JOINED by it, so the winner MINTS. Get that wrong and the control
    /// produces one track where the device produced two.
    func test_control_reproducesRealAnalyserPartition_acrossTheExpiryHorizon() {
        let box = CGRect(x: 400, y: 400, width: 90, height: 90)
        var script: [[CGRect]?] = [[box]]
        // A gap longer than the horizon, then the same person standing in the same place.
        script.append(contentsOf: [[CGRect]?](repeating: [], count: VideoTrackAnalyser.trackExpiryFrames + 2))
        script.append([box])

        let timeline = sealTimeline(script)
        XCTAssertEqual(timeline.tracks.count, 2, "past the horizon the second sighting must start a new track")

        let result = replay(timeline, control)
        XCTAssertTrue(result.matchesSealedPartition)
        XCTAssertEqual(result.expiredTrackCount, 1)
    }

    /// THE CONTROL CHECK HAS TEETH. A different rule over the same sealed timeline must NOT report a match —
    /// otherwise `matchesSealedPartition` would be a constant `true` and the validity check would be
    /// decoration.
    func test_controlCheck_failsForARuleThatIsNotTheControl() {
        let timeline = sealTimeline(Walk.script())
        XCTAssertFalse(replay(timeline, .iou(threshold: 0.05)).matchesSealedPartition)
        XCTAssertFalse(replay(timeline, .scaleNormalised(centroidTolerance: 0.5,
                                                         scaleBand: 2.0)).matchesSealedPartition)
    }

    // MARK: - Crossings and ambiguity

    /// Two people walking through each other: A moves right, B moves left at the same speed, they are
    /// coincident in x at the midpoint frame with a small vertical offset, then separate.
    ///
    /// THE SPEED AND THE OFFSET ARE BOTH LOAD-BEARING. They are slow enough and close enough that the pair
    /// spend several frames within a box-width of each other, which is what gives a THRESHOLD something to
    /// admit — at 20 px per frame they were only ever adjacent on the single crossing frame, and every
    /// threshold from 0.05 to 0.3 then produced identical numbers, so the fixture could not show what a loose
    /// threshold costs. The 3 px vertical offset puts the two candidate overlaps within
    /// `VideoTrackAnalyser.ambiguityMargin` of each other at the crossing, which is what makes Pass 1 flag
    /// `associationAmbiguous` at all; widen it and the near-tie disappears.
    private enum Crossing {
        static let side = 60.0
        static let step = 8.0
        static let verticalOffset = 3.0
        static let centreY = 300.0
        static let lastFrame = 20
        static let startX = 250.0

        static func script() -> [[CGRect]?] {
            (0...lastFrame).map { f in
                [rectA(f), rectB(f)]
            }
        }

        static func rectA(_ f: Int) -> CGRect {
            let a = startX + step * Double(f)
            return CGRect(x: a - side / 2, y: centreY - side / 2, width: side, height: side)
        }

        static func rectB(_ f: Int) -> CGRect {
            let b = startX + step * Double(lastFrame) - step * Double(f)
            return CGRect(x: b - side / 2, y: centreY + verticalOffset - side / 2,
                          width: side, height: side)
        }

        /// The partition a rule that LOST the crossing would produce: A's boxes up to the midpoint then B's
        /// after it, and the mirror image. Same frames, same spans, same observation counts — a different
        /// grouping of the same detections, which is exactly what an identity swap is.
        static func swappedPartition() -> [[VideoAssociationProbe.ObservationKey]] {
            let mid = lastFrame / 2
            func key(_ f: Int, _ rect: CGRect) -> VideoAssociationProbe.ObservationKey {
                VideoAssociationProbe.ObservationKey(frame: f, rect: rect)
            }
            return [
                (0...lastFrame).map { f in key(f, f <= mid ? rectA(f) : rectB(f)) },
                (0...lastFrame).map { f in key(f, f <= mid ? rectB(f) : rectA(f)) },
            ]
        }
    }

    /// **THE PROBE REPORTS THE OPPORTUNITY FOR AN IDENTITY SWAP. IT CANNOT REPORT THE SWAP, and an earlier
    /// draft of this comment said it could.**
    ///
    /// At a crossing, more than one live track legitimately fits the same detection and the greedy step picks
    /// one. That matters far beyond the track count: the live code promotes a WHOLE track's `personID` off a
    /// single matched observation and then backtrack-corrects the earlier ambiguous ones, so a detection that
    /// lands on the wrong track hands one person's frames the other person's keep-or-obscure verdict.
    ///
    /// What the probe CANNOT do about that is tell a correct crossing from a swapped one. `ReplayTrack`
    /// carries frames and rects and no identity, so the swapped partition {A0..A9 + B10..B20} and the correct
    /// one produce identical track counts, identical observation counts, identical handoffs and — because the
    /// second assignment at a crossing frame has its only rival already in `trackTaken` — an identical
    /// `contestedDetections`. `test_crossing_aSwappedPartitionIsIndistinguishableFromACorrectOne` pins that
    /// as a known limit rather than leaving it as an assumption.
    ///
    /// What it CAN do is refuse to hide that the choice existed, and it reports that two ways, both asserted
    /// here. `marginAmbiguousDetections` is production's own near-tie test. `contestedDetections` is the
    /// broader honest count — every detection more than one still-unclaimed track passed the gate for — and
    /// must be at least as large.
    func test_crossing_probeReportsTheAmbiguityRatherThanPickingSilently() {
        let timeline = sealTimeline(Crossing.script())
        let sealedAmbiguous = timeline.tracks
            .flatMap(\.observations)
            .filter(\.associationAmbiguous)
            .count
        XCTAssertGreaterThan(sealedAmbiguous, 0, "the fixture must actually produce a contested crossing")

        let result = replay(timeline, control)
        // EXACT EQUALITY HOLDS ONLY BECAUSE EVERY FACE HERE IS A STRANGER — see the test below for the
        // identity-carrying case, where `finalize` erases the sealed flags and the two part company.
        XCTAssertEqual(result.marginAmbiguousDetections, sealedAmbiguous,
                       "on a stranger-only clip the probe's near-tie count must match the flags Pass 1 sealed")
        XCTAssertGreaterThanOrEqual(result.contestedDetections, sealedAmbiguous,
                                    "every near-tie is contested; the reverse need not hold")
        XCTAssertGreaterThan(result.contestedDetections, 0)
    }

    /// **THE ONE DIFFERENTIAL TIE BETWEEN THE PROBE'S AMBIGUITY METER AND PRODUCTION IS PROVEN ONLY ON THE
    /// IDENTITY-FREE PATH, AND IS KNOWABLY VIOLATED ON THE OTHER ONE.**
    ///
    /// The test above asserts `marginAmbiguousDetections == sealedAmbiguous`. That equality is a property of
    /// stranger fixtures. On a real sealed timeline any track that gets recognised has its
    /// `associationAmbiguous` flags REWRITTEN TO FALSE by `VideoTrackAnalyser.finalize`'s backtrack
    /// correction, so the flags surviving on disk systematically UNDER-count the near-ties Pass 1 actually
    /// saw — while the probe, which never looks at identity, counts them all.
    ///
    /// The direction matters. A reader diffing the probe's `marginAmbiguous` against the sealed flags on a
    /// device clip will find the probe higher and could read that as the probe over-reporting. It is not: it
    /// is the flags having been cleared on purpose. Same clip, same association, two different questions.
    func test_marginAmbiguousDivergesFromTheSealedFlagsOnceATrackIsRecognised() {
        let person = UUID()
        let recognisedCrossing = Crossing.script().map { frame in
            frame?.map { recognised($0, person: person) }
        }
        let timeline = seal(recognisedCrossing)

        XCTAssertTrue(timeline.tracks.allSatisfy { $0.verdict == .keep },
                      "the fixture must actually drive finalize's KEEP branch")
        let sealedAmbiguous = timeline.tracks.flatMap(\.observations).filter(\.associationAmbiguous).count
        XCTAssertEqual(sealedAmbiguous, 0, "backtrack correction erases every ambiguous flag on a kept track")

        let result = replay(timeline, control)
        XCTAssertGreaterThan(result.marginAmbiguousDetections ?? 0, sealedAmbiguous,
                             "the probe counts near-ties the sealed flags no longer record")
    }

    /// **A SWAPPED CROSSING PRINTS IDENTICALLY TO A CORRECT ONE. Pinned, so nobody reads the report's rows as
    /// evidence that identities were preserved.**
    ///
    /// Built by hand: the same twenty-one frames and the same two spans as the sealed crossing, but with the
    /// two people's observations exchanged from the crossing frame onward — the partition a rule that lost
    /// the crossing would produce. Every number the SWEEP and CLIPRULE rows carry comes out the same. Only
    /// `partition` differs, and `partition` is never printed.
    func test_crossing_aSwappedPartitionIsIndistinguishableFromACorrectOne() {
        let correct = replay(sealTimeline(Crossing.script()), control)
        XCTAssertEqual(correct.stats.trackCount, 2)

        let swapped = VideoAssociationProbe.statsFor(Crossing.swappedPartition())
        XCTAssertEqual(swapped.trackCount, correct.stats.trackCount)
        XCTAssertEqual(swapped.observationCounts, correct.stats.observationCounts)
        XCTAssertEqual(swapped.handoffGaps, correct.stats.handoffGaps)
        XCTAssertEqual(swapped.medianObservations, correct.stats.medianObservations)
        XCTAssertNotEqual(VideoAssociationProbe.canonicalise(Crossing.swappedPartition()), correct.partition,
                          "the two partitions really are different — only every REPORTED number agrees")
    }

    /// **WHY A ONE-PERSON CLIP CANNOT SETTLE THE QUESTION ON ITS OWN, and what does.**
    ///
    /// On the walk fixture, simply LOWERING the IoU threshold also yields one track — so read alone, that
    /// clip is equally consistent with "the threshold is too high" and with "the metric is wrong". The two
    /// hypotheses only come apart when more than one person is in shot, because a threshold low enough to
    /// re-knit a growing face is also low enough to let a detection reach a track it does not belong to.
    ///
    /// That is what this asserts, on the crossing: dropping the threshold to 0.05 leaves the track count
    /// alone (two people still make two tracks) while driving the CONTESTED count up — detections that more
    /// than one live track could have taken. The scale-normalised gate reaches the same one-track answer on
    /// the walk WITHOUT paying that price here. Track count alone would have missed the whole distinction,
    /// which is why `contestedDetections` exists and why the report tells the reader never to read one
    /// without the other.
    func test_loweringTheIoUThresholdBuysContinuityWithIdentity_theScaleGateDoesNot() {
        let crossing = sealTimeline(Crossing.script())

        let atControl = replay(crossing, control)
        let atLoose = replay(crossing, .iou(threshold: 0.05))
        XCTAssertEqual(atLoose.stats.trackCount, atControl.stats.trackCount,
                       "two people still make two tracks — the count hides the damage entirely")
        XCTAssertGreaterThan(atLoose.contestedDetections, atControl.contestedDetections,
                             "a lower threshold lets detections reach tracks they do not belong to")

        // The same gate that collapses the walk to one track does not manufacture ambiguity here.
        let scaleGate = replay(crossing, .scaleNormalised(centroidTolerance: 0.5, scaleBand: 2.0))
        XCTAssertEqual(scaleGate.stats.trackCount, 2, "two people must stay two people")
        XCTAssertLessThan(scaleGate.contestedDetections, atLoose.contestedDetections)
        XCTAssertLessThanOrEqual(scaleGate.contestedDetections, atControl.contestedDetections,
                                 "and it must be no more ambiguous here than today's rule already is")
    }

    /// A clip with one person in it has nothing to contest, so `contestedDetections` cannot simply be
    /// counting frames. Without this, the assertion above would pass for a meter that always fired.
    func test_contestedDetections_isZeroWhenNobodyCompetes() {
        let timeline = sealTimeline((0..<10).map { f in
            [CGRect(x: 100 + Double(f) * 8, y: 200, width: 70, height: 70)]
        })
        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(replay(timeline, control).contestedDetections, 0)
    }

    // MARK: - Frame reconstruction

    /// The reconstruction has to recover EVERY detection and has to emit the frames nobody was seen on.
    /// Skipping empty frames would age tracks out later than the device did, which would quietly change the
    /// expiry behaviour the control depends on.
    func test_reconstructFrames_recoversEveryDetectionAndKeepsEmptyFrames() {
        let timeline = sealTimeline([
            [CGRect(x: 10, y: 10, width: 40, height: 40), CGRect(x: 400, y: 400, width: 40, height: 40)],
            [],
            [CGRect(x: 14, y: 12, width: 40, height: 40)],
        ])
        let frames = VideoAssociationProbe.reconstructFrames(timeline)

        XCTAssertEqual(frames.count, 3, "frames 0...maxFrameIndex, including the empty one")
        XCTAssertEqual(frames[0].rects.count, 2)
        XCTAssertEqual(frames[1].rects.count, 0)
        XCTAssertEqual(frames[2].rects.count, 1)
        XCTAssertEqual(frames.reduce(0) { $0 + $1.rects.count },
                       timeline.tracks.reduce(0) { $0 + $1.observations.count },
                       "every sealed observation must reappear exactly once")
        XCTAssertFalse(frames.contains { $0.isFailClosed })
    }

    /// The fail-closed frame is recognised as such, and it is the ONLY observation on its frame — the
    /// invariant the conflict counter exists to police.
    func test_reconstructFrames_marksTheFailClosedFrame() {
        let timeline = sealTimeline([[CGRect(x: 10, y: 10, width: 40, height: 40)], nil],
                                    frameSize: CGSize(width: 320, height: 240))
        let frames = VideoAssociationProbe.reconstructFrames(timeline)
        XCTAssertFalse(frames[0].isFailClosed)
        XCTAssertTrue(frames[1].isFailClosed)
        XCTAssertEqual(frames[1].rects, [CGRect(x: 0, y: 0, width: 320, height: 240)])
    }

    // MARK: - Prediction

    /// A one-observation track has no trend to fit, so the prediction is its last box held still — the same
    /// thing IoU compares against. That floor is deliberate: a fragment seen once says nothing about where it
    /// was going, and inventing a velocity for it would be the probe flattering itself.
    func test_predict_singleObservationTrackHoldsStill() {
        let rect = CGRect(x: 100, y: 100, width: 50, height: 50)
        let p = VideoAssociationProbe.predict(frames: [4], rects: [rect], atFrame: 5)
        XCTAssertEqual(p?.centroid.x, rect.midX)
        XCTAssertEqual(p?.centroid.y, rect.midY)
        XCTAssertEqual(p?.scale ?? 0, 50, accuracy: 1e-9)
        XCTAssertEqual(p?.dt, 1)
    }

    /// With a trend, the prediction extrapolates both the centroid and the size — which is the entire reason
    /// a growing face can be followed at all.
    func test_predict_extrapolatesCentroidAndScale() {
        let rects = [
            CGRect(x: 0, y: 0, width: 100, height: 100),
            CGRect(x: 100, y: 0, width: 200, height: 200),
        ]
        let p = VideoAssociationProbe.predict(frames: [0, 1], rects: rects, atFrame: 2)
        // Centroid went 50 -> 200 in one frame, so frame 2 is predicted at 350.
        XCTAssertEqual(p?.centroid.x ?? 0, 350, accuracy: 1e-6)
        // Scale doubled in one frame, so frame 2 is predicted at 400.
        XCTAssertEqual(p?.scale ?? 0, 400, accuracy: 1e-6)
    }

    /// Runaway extrapolation is clamped. A fast-growing track across a long gap must not predict a face so
    /// large that no detection could satisfy the gate — that would fail CLOSED in the measurement, quietly
    /// making the alternative rule look worse than it is.
    func test_predict_clampsRunawayScaleExtrapolation() {
        let rects = [
            CGRect(x: 0, y: 0, width: 100, height: 100),
            CGRect(x: 0, y: 0, width: 200, height: 200),
        ]
        let p = VideoAssociationProbe.predict(frames: [0, 1], rects: rects, atFrame: 21)
        XCTAssertEqual(p?.scale ?? 0, 200 * VideoAssociationProbe.scaleExtrapolationClamp, accuracy: 1e-6)
    }

    // MARK: - Stats plumbing

    /// The probe's handoff and observation numbers must be the SAME arithmetic the A82 meter reports, or a
    /// before/after comparison is measuring two different things. They are, because `statsFor` rebuilds a
    /// timeline and calls `missedFrameStats()` rather than counting anything itself — asserted here against
    /// the sealed timeline's own numbers under the control.
    func test_statsFor_agreesWithTheA82MeterOnTheSealedTimeline() {
        let timeline = sealTimeline(Walk.script())
        let sealed = timeline.missedFrameStats()
        let replayed = replay(timeline, control).stats

        XCTAssertEqual(replayed.observationCounts, sealed.observationCounts)
        XCTAssertEqual(replayed.handoffGaps, sealed.handoffGaps)
        XCTAssertEqual(replayed.trackCount, sealed.trackCount)
        XCTAssertEqual(replayed.medianObservations, sealed.medianObservations)
    }

    // MARK: - Report

    private func clip(_ timeline: VideoTrackTimeline) -> VideoAssociationProbeReport.ClipInput {
        VideoAssociationProbeReport.ClipInput(id: UUID(), createdAt: Date(timeIntervalSince1970: 0),
                                             timeline: timeline)
    }

    func test_report_statesTheControlPassedAndCarriesTheSweep() {
        let text = VideoAssociationProbeReport.build(
            clips: [clip(sealTimeline(Walk.script()))],
            generatedAt: Date(timeIntervalSince1970: 0), buildNumber: "2401")

        XCTAssertTrue(text.contains("CONTROL PASSES"), "a faithful run must say so")
        XCTAssertFalse(text.contains("CONTROL FAILED"))
        XCTAssertTrue(text.contains("IoU@0.30"), "the control row must be labelled")
        XCTAssertTrue(text.contains("PURELY TEMPORAL"),
                      "the handoff definition's preamble must travel with the numbers")
        XCTAssertTrue(text.contains("build 2401"))
        XCTAssertTrue(text.contains("RULE rule=iou:0.30"), "the machine-readable half must be present")
    }

    /// **AN UNMEASURED SAFETY NUMBER MUST NOT PRINT AS A MEASURED ZERO.** The near-tie margin is a distance
    /// in IoU units, so `replay` computes it for `.iou` rules and not for `.scaleNormalised` ones. Printed as
    /// `0` next to an IoU row's real count it reads as "the scale-normalised gate removed every near-tie",
    /// which flatters exactly the rules the report exists to evaluate. It prints `n/a`, and the file says
    /// what `n/a` means, because a chart is meant to be buildable from this file alone.
    func test_report_marginAmbiguousReadsNotMeasuredForTheScaleNormalisedRules() {
        let crossing = clip(sealTimeline(Crossing.script()))
        let text = VideoAssociationProbeReport.build(
            clips: [crossing],
            rules: [.iou(threshold: VideoTrackAnalyser.continueIoU),
                    .scaleNormalised(centroidTolerance: 0.5, scaleBand: 2.0)],
            generatedAt: Date(timeIntervalSince1970: 0), buildNumber: nil)

        // "RULE rule=", not "RULE " — the human blocks are free to start with any word, and a prefix filter
        // that is not the machine token picks one of them up. That is a real hazard for anyone charting off
        // this file, so the test parses it the way the file's own legend says to.
        let ruleLines = text.split(separator: "\n").filter { $0.hasPrefix("RULE rule=") }
        XCTAssertEqual(ruleLines.count, 2)
        XCTAssertTrue(ruleLines[0].contains("marginAmbiguous=") && !ruleLines[0].contains("marginAmbiguous=n/a"),
                      "the IoU row carries a real count")
        XCTAssertTrue(ruleLines[1].contains("marginAmbiguous=n/a"),
                      "the scale-normalised row must say NOT MEASURED, never 0")
        XCTAssertTrue(text.contains("marginAmbiguous=n/a is NOT zero"),
                      "and the file must explain it, since it is parsed without this test present")
    }

    /// **THE THREE CONSTANTS THE CONTROL RAN ON ARE RECORDED IN THE FILE.** The probe pins production's
    /// association ALGORITHM but reads its NUMBERS live, so retuning one of them (A67 names
    /// `trackExpiryFrames` as the tuning dial) silently moves the "before" row. Printing them is what makes
    /// two reports checkably comparable instead of comparable by assumption.
    func test_report_recordsTheProductionConstantsTheControlRanOn() {
        let text = VideoAssociationProbeReport.build(
            clips: [clip(sealTimeline(Walk.script()))],
            generatedAt: Date(timeIntervalSince1970: 0), buildNumber: nil)

        XCTAssertTrue(text.contains("PRODUCTION CONSTANTS THIS RUN USED"))
        XCTAssertTrue(text.contains("CONSTANTS continueIoU=0.30 trackExpiryFrames="
                                    + "\(VideoTrackAnalyser.trackExpiryFrames) ambiguityMargin=0.08"),
                      "the machine-readable half must carry them too, on one parseable line")
    }

    /// **THE LOUD FAILURE.** A sealed timeline whose OBSERVATIONS were regrouped after Pass 1 sealed them is
    /// no longer the association Pass 1 produced, so the control cannot reproduce it. The report must say
    /// that in a banner and must NOT print a clean-looking sweep over it.
    ///
    /// THE FIXTURE IS HAND-FUSED AND STANDS IN FOR NOTHING IN THE APP, which is the honest description and
    /// the one an earlier draft of this comment did not give. It claimed the fusion was "exactly what a loupe
    /// Show-anyway correction does". It is not — see
    /// `test_report_aShowAnywayCorrectionLeavesTheControlPassing`, which drives the real correction and
    /// watches the control pass. No code path in the app regroups a sealed timeline's observations; this
    /// fixture exists only to prove the banner fires when something does.
    func test_report_shoutsWhenTheControlCannotReproduceTheSealedTimeline() {
        let timeline = sealTimeline(Walk.script())
        // Fuse the first two tracks into one. Nothing about the detections changed, but the PARTITION is now
        // something association could not have produced.
        let fused = VideoTrackTimeline(tracks: [
            VideoTrack(id: UUID(),
                       observations: (timeline.tracks[0].observations + timeline.tracks[1].observations)
                           .sorted { $0.frameIndex < $1.frameIndex },
                       personID: nil, personName: nil, verdict: .obscure),
        ] + timeline.tracks.dropFirst(2))

        let text = VideoAssociationProbeReport.build(
            clips: [clip(fused)], generatedAt: Date(timeIntervalSince1970: 0), buildNumber: nil)

        XCTAssertTrue(text.contains("CONTROL FAILED"))
        XCTAssertTrue(text.contains("WORTHLESS"), "the banner must say plainly that the sweep cannot be read")
        XCTAssertTrue(text.contains("FAIL"), "the per-clip row must be marked")
        XCTAssertFalse(text.contains("CONTROL PASSES"))
    }

    /// **A LOUPE SHOW-ANYWAY CORRECTION IS NOT A CAUSE OF CONTROL FAILURE, and the banner used to name it as
    /// one.** `applyingEditorialReveal` and `applyingEditorialObscure` rewrite a track's verdict,
    /// `editorialReveal`, `personID` and `personName` and never touch its `observations`, so the partition
    /// they leave behind is bit-identical and the control still reproduces it exactly.
    ///
    /// Pinned in both directions, because a diagnostic that sends its reader down a ruled-out path costs more
    /// than one that says nothing. If either method ever starts regrouping observations, this fails and the
    /// banner's ruled-out note has to be revisited with it.
    func test_report_aShowAnywayCorrectionLeavesTheControlPassing() {
        let timeline = sealTimeline(Walk.script())
        let trackID = timeline.tracks[0].id
        let revealed = timeline.applyingEditorialReveal(trackID: trackID)
        let reobscured = revealed.applyingEditorialObscure(trackID: trackID)

        XCTAssertTrue(revealed.tracks[0].editorialReveal == true, "the correction must actually have applied")
        for corrected in [revealed, reobscured] {
            XCTAssertEqual(VideoAssociationProbe.sealedPartition(corrected),
                           VideoAssociationProbe.sealedPartition(timeline),
                           "an editorial correction must not move a single observation")
            XCTAssertTrue(replay(corrected, control).matchesSealedPartition)
        }

        let text = VideoAssociationProbeReport.build(
            clips: [clip(revealed)], generatedAt: Date(timeIntervalSince1970: 0), buildNumber: nil)
        XCTAssertTrue(text.contains("CONTROL PASSES"))
        XCTAssertFalse(text.contains("CONTROL FAILED"))
    }

    /// **A MATCHING PARTITION IS NOT A PASSING CONTROL, and the file used to print both verdicts at once.**
    ///
    /// `isWholeFrameFailClosed` recognises Pass 1's synthetic whole-frame track by shape alone: one
    /// observation, a box at the origin enclosing every other box, the `-1` no-score sentinel, no match, no
    /// person. A REAL face can satisfy all five — `-1` is what `Matcher.match` returns for every face when
    /// the roster is empty, not a rare sentinel — and when it does, `reconstructFrames` marks that frame
    /// fail-closed and the replay skips association on it entirely, minting one track per detection.
    ///
    /// On a frame where production ALSO minted one track per detection (an empty candidate list, which is
    /// every clip's frame 0) the two partitions come out identical, so `clipsDivergingFromSealed` is 0 while
    /// the run is one the harness itself knows it replayed differently. The file used to print its
    /// "replayed wrongly" warning and then "CONTROL PASSES" three lines later, and
    /// `VideoAssociationProbeDump.Outcome.controlPassed` — the value the on-device status line reads — used
    /// to ignore the conflict entirely and say PASS. Both now fail, and this is the fixture that says so.
    func test_report_aFailClosedConflictFailsTheControlEvenWhenThePartitionMatches() {
        // Hand-built, because Pass 1 cannot produce it: the fail-closed branch returns before any other
        // detection is recorded. A real face at the origin, big enough to enclose the clip, alongside a
        // second face on the same frame.
        func observation(_ frame: Int, _ rect: CGRect) -> VideoTrackObservation {
            VideoTrackObservation(frameIndex: frame, rect: rect, isMatch: false, similarity: -1,
                                  personID: nil, personName: nil, associationAmbiguous: false)
        }
        let enclosing = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let face = CGRect(x: 100, y: 100, width: 80, height: 80)
        let faceNext = CGRect(x: 104, y: 102, width: 80, height: 80)
        let timeline = VideoTrackTimeline(tracks: [
            VideoTrack(id: UUID(), observations: [observation(0, enclosing)],
                       personID: nil, personName: nil, verdict: .obscure),
            VideoTrack(id: UUID(), observations: [observation(0, face), observation(1, faceNext)],
                       personID: nil, personName: nil, verdict: .obscure),
        ])

        let result = replay(timeline, control)
        XCTAssertEqual(result.failClosedFrameConflicts, 1, "the heuristic must misfire on this fixture")
        XCTAssertTrue(result.matchesSealedPartition,
                      "and the partitions must still agree — that is the whole trap")

        let text = VideoAssociationProbeReport.build(
            clips: [clip(timeline)], generatedAt: Date(timeIntervalSince1970: 0), buildNumber: nil)
        XCTAssertTrue(text.contains("CONTROL FAILED"), "a known-wrong replay is a failed control")
        XCTAssertFalse(text.contains("CONTROL PASSES"),
                       "the file must not print both verdicts over the same run")
        XCTAssertTrue(text.contains("WORTHLESS"))
    }

    /// An empty pocket is not a clean bill of health. A report over no clips must say there was nothing to
    /// replay rather than printing a sweep of zeroes that reads like a result.
    func test_report_refusesToLookCleanWithNoClips() {
        let text = VideoAssociationProbeReport.build(
            clips: [], generatedAt: Date(timeIntervalSince1970: 0), buildNumber: nil)
        XCTAssertTrue(text.contains("NOTHING BELOW MEANS ANYTHING"))
        XCTAssertFalse(text.contains("CONTROL PASSES"))
    }

    /// Decimals default to the C locale, so a ZA-region device does not write commas into a file whose
    /// machine-readable half is parsed by splitting on spaces. Same property, and the same reasoning, as
    /// `VideoSweepCadenceReport.decimalLocale`.
    ///
    /// BOTH HALVES ARE ASSERTED, and the second is the one that gives the first its meaning. That the default
    /// prints a dot would also be true of a function that ignored its `locale` argument entirely and
    /// hard-coded the separator; feeding it a comma locale and getting a comma back is what proves the
    /// default is a CHOICE the function honours rather than a constant baked into the format string.
    func test_report_decimalsDefaultToTheCLocaleButHonourAnExplicitOne() {
        XCTAssertEqual(VideoAssociationProbeReport.dec(5.5), "5.5", "the default must be locale-free")
        XCTAssertEqual(VideoAssociationProbeReport.dec(5.5, locale: Locale(identifier: "af_ZA")), "5,5",
                       "an explicitly-passed locale must be honoured, or the default proves nothing")
        XCTAssertEqual(VideoAssociationProbeReport.dec(nil), "-")
        XCTAssertEqual(VideoAssociationProbeReport.machineLabel(.iou(threshold: 0.3)), "iou:0.30")
        XCTAssertEqual(
            VideoAssociationProbeReport.machineLabel(.scaleNormalised(centroidTolerance: 0.5, scaleBand: 2)),
            "sn:0.50:2.0")
    }

    /// The sweep must always contain the control, whatever rule set it is handed — a report that cannot state
    /// its own validity is worse than no report.
    func test_defaultRules_alwaysContainTheControl() {
        let withoutIt = VideoAssociationProbeReport.defaultRules(iouThresholds: [0.1, 0.5],
                                                                centroidTolerances: [0.5],
                                                                scaleBands: [2])
        XCTAssertTrue(withoutIt.contains { $0.isControl },
                      "the control must be re-inserted even when the caller leaves it out")
    }
}

/// Scripted per-frame recognizer. `nil` for a frame is a detector failure, which drives Pass 1's fail-closed
/// whole-frame branch. Named apart from `VideoTrackAnalyserTests`' equivalent so the two files stay
/// independent — this one is deliberately a duplicate, because a shared fixture between two test files means
/// changing one test's needs silently changes the other's inputs.
private final class ProbeScriptedRecognizer: VideoFrameRecognizing, @unchecked Sendable {
    private let frames: [[RecognizedFace]?]
    private var index = 0

    init(frames: [[RecognizedFace]?]) { self.frames = frames }

    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        defer { index += 1 }
        return index < frames.count ? frames[index] : []
    }
}
