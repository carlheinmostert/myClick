import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// A67 — the fail-open on a frame the detector missed, and the hold that closes it.
///
/// THE DEFECT. A track carries observations only for frames a face was actually detected on. Pass 2 asked
/// the timeline for boxes frame by frame, and on a frame with no observation it got none — so a frame the
/// detector blinked on shipped that face unblurred, in a clip whose whole-clip verdict was OBSCURE. That
/// inverts the project's fail-closed rule: a frame the pipeline could not decide is exactly the frame that
/// must obscure.
///
/// THE HOLD HAS TWO HALVES, and they are different questions. A gap INSIDE a track's span is covered for its
/// whole length: the person was found before it and found again after it, so they were demonstrably there.
/// Frames past a track's LAST sighting stay bounded at `VideoTrack.maxHeldMisses`, where nothing says the
/// person is still in shot. "Whole length" is made finite by `VideoTrackAnalyser.trackExpiryFrames`, which is
/// tested in `VideoTrackAnalyserTests` — the two only work together.
///
/// THE DIRECTION CONSTRAINT is what most of this file is about. The hold is only allowed to make output MORE
/// obscured. `test_keepTrack_*`, `test_editorialReveal_*` and `test_observedFrames_*` are the tests that fail
/// if it ever starts obscuring LESS, or starts covering a face that was previously shown clear on purpose.
///
/// THE `A82` SECTION AT THE BOTTOM IS A DIFFERENT DEFECT, measured by the same function. A67 is about holes
/// INSIDE a track's span; A82 is about the track ENDING and another one starting — one person split into
/// fragments, each collecting its own PROTOCOL §8.15 verdict. `deviceBaseline()` is the real eighteen-track
/// dump off Carl's phone, so the instrument is verifiable with no device at all, and
/// `test_a82_theA67NumbersAreBlindToFragmentation` is the one that says why A67 could not have caught it.
final class VideoTrackTimelineHoldTests: XCTestCase {

    private let personA = UUID()

    private func obs(_ frame: Int, _ rect: CGRect, match: Bool = false,
                     ambiguous: Bool = false) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: rect, isMatch: match,
                              similarity: match ? 0.8 : 0.1,
                              personID: match ? personA : nil,
                              personName: match ? "A" : nil,
                              associationAmbiguous: ambiguous)
    }

    private func box(_ i: Int) -> CGRect { CGRect(x: 10 + i, y: 10, width: 20, height: 20) }

    /// A stranger track seen on `frames`, with a whole-clip obscure verdict.
    private func obscureTrack(frames: [Int]) -> VideoTrack {
        VideoTrack(id: UUID(), observations: frames.map { obs($0, box($0)) },
                   personID: nil, personName: nil, verdict: .obscure)
    }

    // MARK: - The defect, and that it is genuinely exercised

    /// THE CORE ASSERTION. Observed at 0 and 2, missed at 1. Frame 1 used to blur nothing.
    ///
    /// Restore the old fail-open (`blurBoxes` guarding on an observation existing, or `obscuringBox`
    /// returning nil when there is none) and this test fails — that is the mutation check.
    func test_missedInteriorFrame_holdsPreviousBox() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 2])])

        // GUARD AGAINST A VACUOUS PASS: frame 1 must genuinely have no observation, or this test is
        // asserting over the ordinary observed path and proving nothing about the defect.
        XCTAssertNil(timeline.tracks[0].observations.first(where: { $0.frameIndex == 1 }),
                     "frame 1 must have NO observation — otherwise this is not the missed-frame case")
        XCTAssertEqual(timeline.missedFrameStats().missedTrackFrames, 1,
                       "exactly one interior missed frame must be present for this test to mean anything")

        XCTAssertEqual(timeline.blurBoxes(onFrame: 1), [box(0)],
                       "a frame the detector missed must blur the last known box, not ship it clear")
    }

    /// The hold is the PREVIOUS box verbatim — it does not grow, pad or reshape. Blur shape is a separate,
    /// open question; this change must not pre-empt it.
    func test_heldBox_isThePreviousRectVerbatim() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [4, 8])])
        XCTAssertEqual(timeline.blurBoxes(onFrame: 5), [box(4)])
        XCTAssertEqual(timeline.blurBoxes(onFrame: 5).first?.size, box(4).size,
                       "the held box must be the same size as the one it was held from")
    }

    /// A whole-frame fail-closed synthetic track (detector threw) also holds across a following miss.
    func test_wholeFrameSyntheticObscure_holds() {
        let whole = CGRect(x: 0, y: 0, width: 80, height: 60)
        let track = VideoTrack(id: UUID(), observations: [obs(0, whole)],
                               personID: nil, personName: nil, verdict: .obscure)
        XCTAssertEqual(VideoTrackTimeline(tracks: [track]).blurBoxes(onFrame: 1), [whole])
    }

    // MARK: - The bound: unbounded INSIDE the span, still bounded past the last sighting

    /// **THE A67 FIX ITSELF.** A gap INSIDE a track's span is covered for its whole length, not for two frames.
    ///
    /// Carl's own footage measured `longestGap=19` against a bound of 2, so about a fifth of a 92-frame clip
    /// shipped a person the system HAD found — found before the gap and found again after it — in the clear.
    /// A bound of any kind fails this from frame 3 on, which is the mutation check.
    func test_interiorGap_isHeldForItsWholeLength_pastTheOldBoundOfTwo() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 20])])

        // GUARD AGAINST A VACUOUS PASS: the gap has to be genuinely longer than the trailing bound, or this
        // test passes under the very behaviour it exists to reject.
        XCTAssertGreaterThan(19, VideoTrack.maxHeldMisses,
                             "the fixture's gap must exceed the trailing bound for this to mean anything")

        for frame in 1...19 {
            XCTAssertEqual(timeline.blurBoxes(onFrame: frame), [box(0)],
                           "frame \(frame) is inside the track's span — the person was found before it and "
                           + "found again after it, so it must not ship them in the clear")
        }
        XCTAssertEqual(timeline.blurBoxes(onFrame: 20), [box(20)], "the real observation resumes")
        XCTAssertEqual(timeline.missedFrameStats().heldTrackFrames, 19,
                       "every interior miss must be inside the hold's blast radius now")
    }

    /// PAST THE LAST SIGHTING, THE OLD BOUND IS UNCHANGED. Nothing says the person is still in shot after a
    /// track's final observation, and holding there for the full expiry horizon is what would cover the whole
    /// picture for a second and a half every time one fail-closed frame minted a whole-frame track.
    func test_holdPastTheLastSighting_isStillBoundedByMaxHeldMisses() {
        XCTAssertEqual(VideoTrack.maxHeldMisses, 2, "the trailing bound this test is written against")
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0])])

        XCTAssertEqual(timeline.blurBoxes(onFrame: 1), [box(0)], "miss 1 past the last sighting holds")
        XCTAssertEqual(timeline.blurBoxes(onFrame: 2), [box(0)], "miss 2 past the last sighting holds")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 3).isEmpty, "past the bound the trailing hold stops")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 99).isEmpty)
    }

    /// A hold looks strictly BACKWARDS, so frame 0 can never hold — there is no earlier observation. This is
    /// what makes the Live Photo poster (which only ever asks for frame 0) provably unaffected.
    func test_frameZero_neverHolds() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [5])])
        XCTAssertTrue(timeline.blurBoxes(onFrame: 0).isEmpty,
                      "nothing precedes frame 0, so no hold can fire there")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 0, nativeSize: CGSize(width: 100, height: 100),
                                         transform: .identity).isEmpty)
    }

    // MARK: - Direction: never LESS obscured, and never newly covering a kept face

    /// A recognised person's track has gaps too. Holding there would newly BLUR a face the product
    /// deliberately shows — more obscured, but in the wrong direction for the product. It must not.
    func test_keepTrack_missedFrame_staysClear() {
        let track = VideoTrack(id: UUID(),
                               observations: [obs(0, box(0), match: true), obs(2, box(2), match: true)],
                               personID: personA, personName: "A", verdict: .keep)
        let timeline = VideoTrackTimeline(tracks: [track])
        XCTAssertTrue(timeline.blurBoxes(onFrame: 1).isEmpty,
                      "a keep track must not start blurring the person it recognised")
        XCTAssertEqual(timeline.missedFrameStats().heldTrackFrames, 0,
                       "a keep track contributes nothing to the hold's blast radius")
    }

    /// An editorial reveal (Show-anyway) is an explicit user instruction to clear the track. The hold must
    /// not quietly re-cover it on the frames the detector missed.
    func test_editorialRevealTrack_missedFrame_staysClear() {
        var track = obscureTrack(frames: [0, 2])
        track.editorialReveal = true
        track.verdict = .keep
        XCTAssertTrue(VideoTrackTimeline(tracks: [track]).blurBoxes(onFrame: 1).isEmpty)
    }

    /// Every frame that HAS an observation must render exactly as it did before the hold existed. The hold
    /// is additive on missed frames only.
    func test_observedFrames_verdictPathUnchanged() {
        let stranger = obscureTrack(frames: [0, 1, 2])
        let known = VideoTrack(id: UUID(),
                               observations: [obs(0, box(50), match: true),
                                              obs(1, box(51), match: true, ambiguous: true),
                                              obs(2, box(52), match: true)],
                               personID: personA, personName: "A", verdict: .keep)
        let timeline = VideoTrackTimeline(tracks: [stranger, known])

        XCTAssertEqual(timeline.blurBoxes(onFrame: 0), [box(0)], "stranger blurs, known clear")
        XCTAssertEqual(Set(timeline.blurBoxes(onFrame: 1)), Set([box(1), box(51)]),
                       "an association-ambiguous frame on a keep track still blurs, as before")
        XCTAssertEqual(timeline.blurBoxes(onFrame: 2), [box(2)])
        XCTAssertEqual(timeline.missedFrameStats().missedTrackFrames, 0,
                       "no gaps here — this test is about the unchanged observed path")
    }

    // MARK: - The two overloads must agree

    /// Native (Pass 2) and display (poster) must produce the SAME box set on a held frame. They used to be
    /// tied together through `faces(onFrame:)`; they are now tied through `obscuringBox` instead, and this
    /// is what pins that they did not drift apart in the swap.
    func test_bothOverloads_agreeOnAHeldFrame() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 5])])
        let native = timeline.blurBoxes(onFrame: 1)
        let display = timeline.blurBoxes(onFrame: 1, nativeSize: CGSize(width: 100, height: 100),
                                         transform: .identity)
        XCTAssertEqual(native.count, 1)
        XCTAssertEqual(native, display, "under an identity transform the two spaces coincide")
    }

    /// The extracted `displayMapping` must be the same arithmetic the two-step form used, including on a
    /// rotated (portrait) clip — otherwise the refactor silently moved every poster box.
    func test_displayMapping_matchesTheTwoStepForm() {
        let native = CGSize(width: 1920, height: 1080)
        let transform = CGAffineTransform(rotationAngle: .pi / 2)
        let rect = CGRect(x: 100, y: 200, width: 50, height: 60)

        let displayRect = CGRect(origin: .zero, size: native).applying(transform)
        let normalize = CGAffineTransform(translationX: -displayRect.minX, y: -displayRect.minY)
        let expected = rect.applying(transform).applying(normalize)

        let actual = rect.applying(VideoTrackTimeline.displayMapping(nativeSize: native,
                                                                    transform: transform))
        XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.0001)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.0001)
        XCTAssertEqual(actual.width, expected.width, accuracy: 0.0001)
        XCTAssertEqual(actual.height, expected.height, accuracy: 0.0001)
    }

    // MARK: - Markers hold with the blur (A93)

    /// A MARKER DRAWS WHEREVER THE BLUR DOES. The asymmetry this test used to pin — render holds, marker
    /// vanishes — was recorded here as "a separate open question", and the device answered it on
    /// 2026-08-14: with detection on a cadence and interior gaps to ~11 frames, the marker blinked out for
    /// most of a real clip's timeline, a tap aimed at a visible marker landed on a gap frame and fell
    /// through to play/pause, and every one of those frames had a BLUR on it with no marker describing it.
    /// The held marker is hidden, identity-less, and carries its track id so the menus act on it.
    func test_faces_holdWithTheBlurOnAMissedFrame() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 5])])
        let held = timeline.faces(onFrame: 1, nativeSize: CGSize(width: 100, height: 100),
                                  transform: .identity)
        XCTAssertEqual(held.count, 1, "the blur is on this frame, so its marker must be too")
        XCTAssertEqual(held[0].id, timeline.tracks[0].id,
                       "a held marker carries the track id — that is what makes it TAPPABLE")
        XCTAssertTrue(held[0].isHidden, "a held marker exists because something is obscured")
        XCTAssertFalse(held[0].isMatch, "a gap frame carries no observation to claim an identity from")
        XCTAssertNil(held[0].name, "no observation, no name")
        XCTAssertEqual(held[0].rect, timeline.blurBoxes(onFrame: 1, nativeSize: CGSize(width: 100, height: 100),
                                                        transform: .identity)[0],
                       "the marker and the blur are the same law, so they must be the same rect")
    }

    /// The bounds travel with the blur's own: past a track's last sighting the trailing hold runs to
    /// `maxHeldMisses` and then BOTH surfaces go empty — a marker never outlives the blur it describes.
    func test_heldMarkers_expireExactlyWithTheBlur() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 5])])
        let native = CGSize(width: 100, height: 100)
        let inBound = 5 + VideoTrack.maxHeldMisses
        XCTAssertFalse(timeline.faces(onFrame: inBound, nativeSize: native, transform: .identity).isEmpty,
                       "inside the trailing bound the blur holds, so the marker holds")
        XCTAssertTrue(timeline.faces(onFrame: inBound + 1, nativeSize: native, transform: .identity).isEmpty,
                      "past the bound the blur is gone and the marker must be gone with it")
        XCTAssertTrue(timeline.blurBoxes(onFrame: inBound + 1).isEmpty,
                      "…and that emptiness is the blur's own, not a marker-only rule")
    }

    // MARK: - Sizing

    func test_missedFrameStats_countsInteriorGapsAndBlastRadius() {
        // Seen at 0,1 then 6 — a four-frame interior hole (2,3,4,5).
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 1, 6])])
        let stats = timeline.missedFrameStats()

        XCTAssertEqual(stats.trackCount, 1)
        XCTAssertEqual(stats.frameCount, 7)
        XCTAssertEqual(stats.missedTrackFrames, 4, "frames 2,3,4,5 were missed inside the span")
        XCTAssertEqual(stats.longestGap, 4)
        XCTAssertEqual(stats.heldTrackFrames, 4,
                       "the interior hold closes ALL four — it used to close 2 and leave the rest open")
    }

    /// THE SIZING MUST AGREE WITH THE RENDER, frame for frame. `missedFrameStats` re-derives the hold rule
    /// rather than calling `obscuringBox` (which would make an O(tracks x frames) diagnostic quadratic in
    /// observations), and two spellings of one rule is exactly how a diagnostic starts describing a render it
    /// no longer matches. This pins them together over a track with an interior gap AND a trailing tail.
    func test_missedFrameStats_heldCount_agreesWithTheBoxesPassTwoWouldDraw() {
        let track = obscureTrack(frames: [1, 9])
        let timeline = VideoTrackTimeline(tracks: [track])
        let stats = timeline.missedFrameStats()

        // Frames 0...(maxFrameIndex) is the window the stats walk; count the frames the render would blur on
        // that have no observation of their own.
        let heldByTheRender = (0...9).filter { frame in
            track.observations.first(where: { $0.frameIndex == frame }) == nil
                && track.obscuringBox(onFrame: frame, backfill: timeline.continuityBackfill()) != nil
        }
        XCTAssertEqual(stats.heldTrackFrames, heldByTheRender.count,
                       "the diagnostic and the render disagree about which frames are held: the render holds "
                       + "\(heldByTheRender)")
        XCTAssertEqual(heldByTheRender, [2, 3, 4, 5, 6, 7, 8],
                       "the interior gap is held whole and frame 0 cannot hold — nothing precedes it")
    }

    func test_missedFrameStats_emptyTimeline() {
        XCTAssertEqual(VideoTrackTimeline(tracks: []).missedFrameStats(),
                       VideoTrackTimeline.MissedFrameStats())
    }

    // MARK: - A82: fragmentation

    /// A stranger track observed on every frame of `frames` except `missing`.
    private func spanTrack(_ frames: ClosedRange<Int>, missing: Set<Int> = [],
                           verdict: VideoTrackVerdict = .obscure) -> VideoTrack {
        VideoTrack(id: UUID(),
                   observations: frames.filter { !missing.contains($0) }.map { obs($0, box($0)) },
                   personID: nil, personName: nil, verdict: verdict)
    }

    /// **THE REAL DEVICE BASELINE.** Five clips of ONE person, pulled off an iPhone 12 mini on build 2401 and
    /// verified twice by hand against the raw dump. Eighteen tracks for one human is the defect A82 exists to
    /// measure, and these are the exact numbers the tracker rewrite has to beat.
    ///
    /// WHAT IS MODELLED AND WHAT IS NOT. Each track carries its real first frame, last frame and observation
    /// COUNT, because those three are everything the statistic reads. Boxes are synthetic — the meter is
    /// purely temporal and `test_a82_handoff_isPurelyTemporal` is what pins that. One track (`1aa00c88`,
    /// 28 observations over frames 380...408, which is 29 frames) genuinely has one interior frame missing;
    /// the dump does not say WHICH, so frame 394 stands in. Nothing asserted here depends on that choice.
    private func deviceBaseline() -> [(clip: String, timeline: VideoTrackTimeline)] {
        [
            (clip: "014d89f6", timeline: VideoTrackTimeline(tracks: [
                spanTrack(0...151),                                     // 20e73697  obs=152
            ])),
            (clip: "66eb5a5d", timeline: VideoTrackTimeline(tracks: [
                spanTrack(134...147),                                   // c9e1fa2f  obs=14
                spanTrack(148...163),                                   // cf9f020b  obs=16
                spanTrack(154...154),                                   // a949cd3e  obs=1, INSIDE cf9f020b
                spanTrack(164...166),                                   // 2444c272  obs=3
                spanTrack(167...179),                                   // 195f22c3  obs=13
                spanTrack(180...250),                                   // 3cc62856  obs=71
                spanTrack(345...345),                                   // a42d4f3c  obs=1
                spanTrack(380...408, missing: [394]),                   // 1aa00c88  obs=28
            ])),
            (clip: "2a1dcc0b", timeline: VideoTrackTimeline(tracks: [   // the walk-toward-camera clip
                spanTrack(17...22),                                     // 5a46d00a  obs=6
                spanTrack(23...27),                                     // 1a5c3979  obs=5
                spanTrack(28...33),                                     // f70e0d73  obs=6
                spanTrack(34...34),                                     // 9f4df5aa  obs=1
                spanTrack(35...35),                                     // d2c44d48  obs=1
                spanTrack(36...36),                                     // d1dfa2b9  obs=1
            ])),
            (clip: "504a3456", timeline: VideoTrackTimeline(tracks: [
                spanTrack(0...17),                                      // 438d9d80  obs=18
                spanTrack(18...18),                                     // 4824b127  obs=1
            ])),
            (clip: "3994bcd7", timeline: VideoTrackTimeline(tracks: [
                spanTrack(0...3),                                       // 1d534f89  obs=4
            ])),
        ]
    }

    /// The fixture has to be the footage before it can be evidence about the footage. Track count, frame
    /// count and per-track observation counts are asserted against the dump BEFORE any statistic is read, so
    /// a mistyped range fails here rather than quietly moving every number below it.
    func test_a82_baselineFixture_matchesTheDeviceDump() {
        let expected: [(clip: String, frames: Int, observations: [Int])] = [
            ("014d89f6", 152, [152]),
            ("66eb5a5d", 409, [14, 16, 1, 3, 13, 71, 1, 28]),
            ("2a1dcc0b", 37, [6, 5, 6, 1, 1, 1]),
            ("504a3456", 19, [18, 1]),
            ("3994bcd7", 4, [4]),
        ]
        for (built, want) in zip(deviceBaseline(), expected) {
            XCTAssertEqual(built.clip, want.clip)
            XCTAssertEqual(built.timeline.tracks.count, want.observations.count,
                           "clip \(want.clip): track count")
            XCTAssertEqual((built.timeline.maxFrameIndex ?? -1) + 1, want.frames,
                           "clip \(want.clip): frame count")
            XCTAssertEqual(built.timeline.tracks.map(\.observations.count), want.observations,
                           "clip \(want.clip): observations per track, in dump order")
        }
    }

    /// **PER CLIP, AGAINST THE DEVICE.** Every handoff number in the dump, reproduced with no device at all.
    func test_a82_reproducesTheDeviceBaseline_perClip() {
        let expected: [(clip: String, tracks: Int, singleObs: Int, handoffs: Int,
                        zeroGap: Int, gaps: [Int], medObs: Double)] = [
            ("014d89f6", 1, 0, 0, 0, [], 152),
            ("66eb5a5d", 8, 2, 7, 4, [0, 0, 0, 0, 9, 34, 94], 13.5),
            ("2a1dcc0b", 6, 3, 5, 5, [0, 0, 0, 0, 0], 3),
            ("504a3456", 2, 1, 1, 1, [0], 9.5),
            ("3994bcd7", 1, 0, 0, 0, [], 4),
        ]
        for (built, want) in zip(deviceBaseline(), expected) {
            let s = built.timeline.missedFrameStats()
            XCTAssertEqual(s.trackCount, want.tracks, "clip \(want.clip): tracks")
            XCTAssertEqual(s.singleObservationTracks, want.singleObs,
                           "clip \(want.clip): one-observation tracks")
            XCTAssertEqual(s.handoffCount, want.handoffs, "clip \(want.clip): handoffs")
            XCTAssertEqual(s.zeroGapHandoffs, want.zeroGap, "clip \(want.clip): zero-gap handoffs")
            XCTAssertEqual(s.handoffGaps, want.gaps, "clip \(want.clip): the gap distribution itself")
            XCTAssertEqual(s.medianObservations ?? -1, want.medObs, accuracy: 0.0001,
                           "clip \(want.clip): median observations per track")
        }
    }

    /// **THE TOTALS.** 18 tracks for ONE person, six of them seen exactly once, thirteen handoffs of which ten
    /// are zero-gap. Pooled by concatenating the per-clip distributions — a handoff is defined WITHIN a clip,
    /// so merging the tracks into one timeline would invent handoffs across clip boundaries.
    func test_a82_reproducesTheDeviceBaseline_totals() throws {
        let perClip = deviceBaseline().map { $0.timeline.missedFrameStats() }
        let pooled = VideoTrackTimeline.MissedFrameStats(
            trackCount: perClip.reduce(0) { $0 + $1.trackCount },
            observationCounts: perClip.flatMap(\.observationCounts).sorted(),
            handoffGaps: perClip.flatMap(\.handoffGaps).sorted())

        XCTAssertEqual(pooled.trackCount, 18, "eighteen tracks for one person, across five clips")
        XCTAssertEqual(pooled.singleObservationTracks, 6)
        XCTAssertEqual(pooled.handoffCount, 13)
        XCTAssertEqual(pooled.zeroGapHandoffs, 10,
                       "ten of the thirteen successors began the very frame after their predecessor ended")
        XCTAssertEqual(pooled.handoffGaps.filter { $0 > 0 }, [9, 34, 94],
                       "the only three handoffs with any daylight in them")
        XCTAssertEqual(pooled.observationCounts,
                       [1, 1, 1, 1, 1, 1, 3, 4, 5, 6, 6, 13, 14, 16, 18, 28, 71, 152])
        XCTAssertEqual(pooled.observationBuckets, [6, 3, 7, 2],
                       "obs1 / obs2to5 / obs6to30 / obs31plus, and they must sum to the track count")
        XCTAssertEqual(pooled.observationBuckets.reduce(0, +), 18)
        XCTAssertEqual(try XCTUnwrap(pooled.medianObservations), 5.5, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(pooled.medianHandoffGap), 0, accuracy: 0.0001)
    }

    /// **WHY A82 EXISTS AT ALL.** On the worst-fragmenting clip in the baseline — one person walking toward
    /// the camera, cut into SIX tracks with five zero-gap handoffs — every A67 fragmentation number reads
    /// ZERO. A67 measures holes INSIDE a track's span; fragmentation is the track ENDING instead of gapping,
    /// so the old instrument is structurally blind to it. Delete A82 and this clip reports a clean bill.
    func test_a82_theA67NumbersAreBlindToFragmentation() throws {
        let clip = try XCTUnwrap(deviceBaseline().first { $0.clip == "2a1dcc0b" })
        let s = clip.timeline.missedFrameStats()

        XCTAssertEqual(s.missedTrackFrames, 0, "A67 sees no missed frame: every track is contiguous")
        XCTAssertEqual(s.longestGap, 0, "A67 sees no gap at all")
        XCTAssertEqual(s.trackCount, 6, "...while six tracks describe one person")
        XCTAssertEqual(s.handoffCount, 5)
        XCTAssertEqual(s.zeroGapHandoffs, 5,
                       "every one of them started the very frame after the last one ended")
    }

    /// A single track cannot hand off to anything — there is no later-starting track.
    func test_a82_singleTrackTimeline_hasNoHandoff() {
        let s = VideoTrackTimeline(tracks: [spanTrack(0...151)]).missedFrameStats()
        XCTAssertEqual(s.handoffCount, 0)
        XCTAssertEqual(s.zeroGapHandoffs, 0)
        XCTAssertEqual(s.handoffGaps, [])
        XCTAssertNil(s.medianHandoffGap,
                     "no handoffs is NOT a median gap of zero — a clip that never fragments and a clip that "
                     + "fragments constantly with adjacent handoffs must not report the same number")
        XCTAssertEqual(s.medianObservations, 152)
    }

    /// An empty timeline reports the default-constructed statistic: nothing counted, both medians absent.
    func test_a82_emptyTimeline_reportsNothingRatherThanZeroes() {
        let s = VideoTrackTimeline(tracks: []).missedFrameStats()
        XCTAssertEqual(s, VideoTrackTimeline.MissedFrameStats())
        XCTAssertEqual(s.observationCounts, [])
        XCTAssertEqual(s.handoffGaps, [])
        XCTAssertEqual(s.observationBuckets, [0, 0, 0, 0], "the histogram still prints every bucket")
        XCTAssertNil(s.medianHandoffGap)
        XCTAssertNil(s.medianObservations)
    }

    /// **THE OVERLAP CASE, ISOLATED.** Track `a949cd3e` in the real dump is a single observation at frame 154
    /// that sits INSIDE `cf9f020b`'s 148...163 span. The successor rule is temporal and does not care: each
    /// of the two hands off to the next track that starts after IT ends, so both point at 164, and the
    /// overlapping track's gap is 9 while the enclosing track's is 0. One track being the successor of two
    /// predecessors is counted once per PREDECESSOR — there are two handoffs here, not one and not three.
    func test_a82_overlappingTrack_handsOffToTheNextTrackStartingAfterIt() {
        let s = VideoTrackTimeline(tracks: [
            spanTrack(148...163),
            spanTrack(154...154),
            spanTrack(164...166),
        ]).missedFrameStats()

        XCTAssertEqual(s.handoffCount, 2, "the last track has no successor and contributes none")
        XCTAssertEqual(s.handoffGaps, [0, 9],
                       "0 from 163 to 164; 9 from the enclosed single observation at 154 to 164")
        XCTAssertEqual(s.zeroGapHandoffs, 1)
    }

    /// **ZERO MEANS ZERO — THE BOUNDARY, PINNED ON BOTH SIDES.** `zeroGapHandoffs` is the headline "one person
    /// cut in two" number, and the only thing separating it from an ordinary re-acquisition is one frame. A
    /// predicate widened by a single frame (`<= 1` instead of `== 0`) would report a detector blinking for one
    /// frame as a split person, on the diag line AND in the report's zeroGap column, and every other assertion
    /// in this file would still pass: no other fixture anywhere has a gap of exactly 1.
    ///
    /// The two timelines below differ by ONE blank frame and nothing else.
    func test_a82_zeroGapHandoff_isExactlyZero_andAOneFrameGapIsNot() {
        let adjacent = VideoTrackTimeline(tracks: [spanTrack(0...9), spanTrack(10...20)]).missedFrameStats()
        XCTAssertEqual(adjacent.handoffGaps, [0], "10 follows 9 with nothing between them")
        XCTAssertEqual(adjacent.zeroGapHandoffs, 1)

        let oneFrameOfDaylight = VideoTrackTimeline(tracks: [spanTrack(0...9), spanTrack(11...20)])
            .missedFrameStats()
        XCTAssertEqual(oneFrameOfDaylight.handoffGaps, [1],
                       "frame 10 has no observation on either track, so the gap is one frame wide")
        XCTAssertEqual(oneFrameOfDaylight.handoffCount, 1, "it is still a handoff...")
        XCTAssertEqual(oneFrameOfDaylight.zeroGapHandoffs, 0,
                       "...but NOT a zero-gap one. A one-frame re-acquisition is not the signature of a "
                       + "person cut in two, and counting it as one inflates the number the tracker rewrite "
                       + "is judged against")
    }

    /// The LAST track in a clip has no successor and contributes no handoff, so N tracks in a simple chain
    /// yield N-1 handoffs rather than N.
    func test_a82_lastTrack_contributesNoHandoff() {
        let s = VideoTrackTimeline(tracks: [spanTrack(0...4), spanTrack(5...9), spanTrack(10...14)])
            .missedFrameStats()
        XCTAssertEqual(s.trackCount, 3)
        XCTAssertEqual(s.handoffCount, 2, "three tracks, two handoffs — the last one hands off to nothing")
        XCTAssertEqual(s.handoffGaps, [0, 0])
    }

    /// **THE DEFINITION IS TEMPORAL AND MUST STAY TEMPORAL.** Two tracks in opposite corners of the frame
    /// still count as a handoff. This is deliberate: the meter exists to compare a tracker BEFORE and AFTER a
    /// rewrite, and coupling it to the geometry that rewrite is about to change would destroy exactly the
    /// comparability it is for. A proximity test added here is a mutation this test must reject.
    func test_a82_handoff_isPurelyTemporal() {
        let farLeft = VideoTrack(id: UUID(),
                                 observations: (0...4).map { obs($0, CGRect(x: 0, y: 0, width: 20, height: 20)) },
                                 personID: nil, personName: nil, verdict: .obscure)
        let farRight = VideoTrack(id: UUID(),
                                  observations: (5...9).map { obs($0, CGRect(x: 1800, y: 1000, width: 20, height: 20)) },
                                  personID: nil, personName: nil, verdict: .obscure)
        let s = VideoTrackTimeline(tracks: [farLeft, farRight]).missedFrameStats()
        XCTAssertEqual(s.handoffCount, 1)
        XCTAssertEqual(s.handoffGaps, [0], "distance between the boxes is not part of the definition")
    }

    /// **THE METER MUST NOT MOVE WHEN A VERDICT DOES.** Fragmentation is a tracking property; keep-vs-obscure
    /// is a recognition property. A run that recognises more people must produce the same fragmentation
    /// numbers, or a before/after comparison measures two things at once and settles nothing.
    func test_a82_isIndependentOfVerdict() {
        let obscured = VideoTrackTimeline(tracks: [
            spanTrack(0...4), spanTrack(5...9), spanTrack(20...20),
        ]).missedFrameStats()
        var keptTracks = [spanTrack(0...4, verdict: .keep), spanTrack(5...9, verdict: .keep),
                          spanTrack(20...20, verdict: .keep)]
        keptTracks[1].editorialReveal = true
        let kept = VideoTrackTimeline(tracks: keptTracks).missedFrameStats()

        XCTAssertEqual(obscured.handoffGaps, kept.handoffGaps)
        XCTAssertEqual(obscured.observationCounts, kept.observationCounts)
        XCTAssertEqual(obscured.handoffGaps, [0, 10], "and the numbers themselves are the expected ones")
        XCTAssertEqual(obscured.singleObservationTracks, 1)
        XCTAssertNotEqual(obscured.heldTrackFrames, kept.heldTrackFrames,
                          "guard against a vacuous pass: the A67 hold DOES move with the verdict, so these "
                          + "two timelines are genuinely different inputs")
    }

    /// A track with no observation at all has no span to place, so it is skipped by both distributions —
    /// exactly as the A67 frame walk already skips it. `VideoTrackAnalyser` cannot produce one; this only
    /// pins what happens if one ever appears, so it cannot become a phantom one-observation track.
    func test_a82_trackWithNoObservations_contributesNothing() {
        let empty = VideoTrack(id: UUID(), observations: [], personID: nil, personName: nil, verdict: .obscure)
        let s = VideoTrackTimeline(tracks: [empty, spanTrack(0...4)]).missedFrameStats()
        XCTAssertEqual(s.trackCount, 2, "it is still a track and is still counted as one")
        XCTAssertEqual(s.observationCounts, [5], "...but it contributes no observation count")
        XCTAssertEqual(s.handoffGaps, [], "and no handoff, in either direction")
        XCTAssertEqual(s.singleObservationTracks, 0, "it must not read as a one-observation track")
    }

    /// The bucket edges, pinned. `obs1` is exactly one observation; the boundaries are 5/6 and 30/31.
    func test_a82_observationBuckets_haveTheBoundariesTheyClaim() {
        let s = VideoTrackTimeline(tracks: [
            spanTrack(0...0),          // 1  -> obs1
            spanTrack(2...3),          // 2  -> obs2to5
            spanTrack(5...9),          // 5  -> obs2to5
            spanTrack(11...16),        // 6  -> obs6to30
            spanTrack(20...49),        // 30 -> obs6to30
            spanTrack(60...90),        // 31 -> obs31plus
        ]).missedFrameStats()
        XCTAssertEqual(s.observationCounts, [1, 2, 5, 6, 30, 31])
        XCTAssertEqual(s.observationBuckets, [1, 2, 2, 1])
        XCTAssertEqual(VideoTrackTimeline.MissedFrameStats.observationBucketLabels,
                       ["obs1", "obs2to5", "obs6to30", "obs31plus"])
    }

    /// The median keeps the half. An even-sized set of frame counts genuinely has a `.5` median and rounding
    /// it away would report a number nobody measured; an empty set has no median at all.
    func test_a82_median_keepsTheHalfAndIsNilForEmpty() throws {
        XCTAssertNil(VideoTrackTimeline.MissedFrameStats.median(sorted: []))
        XCTAssertEqual(VideoTrackTimeline.MissedFrameStats.median(sorted: [7]), 7)
        XCTAssertEqual(try XCTUnwrap(VideoTrackTimeline.MissedFrameStats.median(sorted: [5, 6])),
                       5.5, accuracy: 0.0001)
        XCTAssertEqual(VideoTrackTimeline.MissedFrameStats.median(sorted: [1, 2, 3]), 2)
    }

    // MARK: - Reachable from Pass 1, not just from hand-built structs

    /// END TO END. The real `VideoTrackAnalyser`, fed a detector that finds a stranger, drops one frame,
    /// then finds them again close enough to continue the same track. This is the shape that produces the
    /// marker blinking Carl saw on the strip, and it proves the gap is something Pass 1 actually seals —
    /// not an artefact of the way the other tests build timelines by hand.
    func test_analyserProducedGap_isHeldByPass2() {
        let a = CGRect(x: 10, y: 10, width: 20, height: 20)
        let b = CGRect(x: 12, y: 11, width: 20, height: 20)   // IoU with `a` is well above continueIoU
        let script = HoldScriptedRecognizer(frames: [
            [RecognizedFace(rect: a, isMatch: false, personName: nil, similarity: 0.1, personID: nil)],
            [],   // the detector finds nothing this frame — a silent miss, not a throw
            [RecognizedFace(rect: b, isMatch: false, personName: nil, similarity: 0.1, personID: nil)],
        ])
        var analyser = VideoTrackAnalyser(recognizer: script)
        let img = solidImage()
        analyser.ingest(frame: img, roster: [])
        analyser.ingest(frame: img, roster: [])
        analyser.ingest(frame: img, roster: [])
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1, "the detection must rejoin the SAME track, leaving a gap")
        XCTAssertEqual(timeline.tracks[0].verdict, .obscure)
        XCTAssertEqual(timeline.missedFrameStats().missedTrackFrames, 1,
                       "Pass 1 sealed exactly one interior missed frame")
        XCTAssertEqual(timeline.blurBoxes(onFrame: 1), [a],
                       "the frame the detector silently missed must not ship the stranger in the clear")
    }

    private func solidImage(_ w: Int = 64, _ h: Int = 64) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }
}

/// Local scripted recognizer (the analyser suite's own is file-private). `nil` = the detector threw;
/// `[]` = it ran and found nothing, which is the silent-miss case A67 is about.
private final class HoldScriptedRecognizer: VideoFrameRecognizing, @unchecked Sendable {
    private let frames: [[RecognizedFace]?]
    private var index = 0
    init(frames: [[RecognizedFace]?]) { self.frames = frames }
    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        defer { index += 1 }
        return index < frames.count ? frames[index] : []
    }
}
