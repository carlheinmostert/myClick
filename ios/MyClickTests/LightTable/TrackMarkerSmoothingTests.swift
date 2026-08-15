import XCTest
import CoreGraphics
@testable import MyClick

/// A92 — THE DISPLAY-SIDE MARKER SMOOTHING, and the reset events that keep it honest.
///
/// THE DEFECT THIS CLOSES, device build 2410, Carl: with the timebase fixed (A39) the markers finally sat on
/// the faces, and were "still very jittery". The sealed per-frame boxes shimmer — replaying the real device
/// identity dump (10 clips, 39 tracks, 1969 observations) measured the raw centre reversing direction by 0.05
/// face widths between consecutive frames, with the raw WIDTH breathing by 0.027 on top of that.
///
/// WHAT IS ASSERTED HERE AND WHAT IS NOT. The filter itself is `RectOneEuro`, shared with the live viewfinder
/// and already covered by `FaceStabilizerTests` — nothing here re-tests the One Euro math. These tests own the
/// part A92 actually added: that a near-static input comes out calm, that a real ramp is still tracked with
/// bounded lag, that per-TRACK state does not leak between people or across a discontinuity, and that each of
/// the four reset events reaches the filter. The two thresholds below are read off the same replay the
/// tunables were chosen from, so a regression in either direction goes red.
///
/// WHY SOME OF IT IS A SOURCE-TEXT GUARD. Two seams cannot be reached behaviourally from a unit test: the
/// loupe's `displayFaces` is a private computed property inside a SwiftUI body, and the loop-restart reset
/// lives inside an `AVPlayerItemDidPlayToEndTime` observer that only exists once a real movie is loaded. Both
/// are pinned structurally instead, the same technique and for the same reason as `StripPlateTapTargetTests`.
@MainActor
final class TrackMarkerSmoothingTests: XCTestCase {

    // MARK: - fixtures

    private func face(_ id: UUID, _ rect: CGRect) -> FaceRecord {
        FaceRecord(id: id, rect: rect, isMatch: false, isHidden: true, source: "detected", shape: "rect")
    }

    private let step = 1.0 / 30.0

    /// Frame-to-frame direction reversal of a path's centre, in face widths — the SECOND difference, which is
    /// what shimmer physically is. A perfectly smooth ramp scores zero no matter how fast it moves, so this
    /// measures jitter at any speed and cannot be gamed by simply lagging.
    private func wobble(_ path: [CGRect]) -> Double {
        guard path.count >= 3 else { return 0 }
        var total = 0.0
        for i in 1..<(path.count - 1) {
            let midX = (path[i - 1].midX + path[i + 1].midX) / 2
            let midY = (path[i - 1].midY + path[i + 1].midY) / 2
            let dx = Double(path[i].midX - midX)
            let dy = Double(path[i].midY - midY)
            total += (dx * dx + dy * dy).squareRoot() / Double(path[i].width)
        }
        return total / Double(path.count - 2)
    }

    /// Drive one track through a smoother and collect what would be DRAWN.
    private func drive(_ smoother: TrackMarkerSmoother, id: UUID,
                       boxes: [CGRect], from start: Double = 0) -> [CGRect] {
        boxes.enumerated().map { index, box in
            smoother.smoothed([face(id, box)], seconds: start + Double(index) * step)[0].rect
        }
    }

    /// A still 40pt face at (100, 100) that the detector reports one pixel off in a different direction every
    /// frame — the shimmer, in its purest form.
    private func shimmering(_ count: Int) -> [CGRect] {
        let offsets: [(CGFloat, CGFloat)] = [(0, 0), (1, -1), (-1, 1), (1, 1), (-1, -1), (0, 1), (1, 0)]
        return (0..<count).map { i in
            let o = offsets[i % offsets.count]
            return CGRect(x: 100 + o.0, y: 100 + o.1, width: 40, height: 40)
        }
    }

    /// A subject genuinely crossing the frame at a constant 4 pixels per frame — a tenth of a face width per
    /// frame, which is real walking speed in the device data.
    private func ramping(_ count: Int) -> [CGRect] {
        (0..<count).map { i in
            CGRect(x: 100 + CGFloat(i) * 4, y: 100, width: 40, height: 40)
        }
    }

    // MARK: - the filter, pinned directly

    /// NO FIRST-FRAME LAG. The marker snaps onto the face it is describing; easing in from somewhere would
    /// put it off the face at the one moment there is no smoothed history to justify it.
    func test_firstSample_snapsOntoTheFace() {
        let smoother = TrackMarkerSmoother()
        let raw = CGRect(x: 100, y: 100, width: 40, height: 40)
        XCTAssertEqual(smoother.smoothed([face(UUID(), raw)], seconds: 0)[0].rect, raw)
    }

    /// THE COMPLAINT, PINNED. A near-static input must come out substantially calmer than it went in.
    /// The 0.5x bar is deliberately looser than the 0.33x the device replay measured, so ordinary retuning
    /// has room and only a real regression trips it.
    func test_nearStaticInput_smoothsWellBelowItsOwnJitter() {
        let smoother = TrackMarkerSmoother()
        let raw = shimmering(40)
        let drawn = drive(smoother, id: UUID(), boxes: raw)
        let before = wobble(raw)
        let after = wobble(drawn)
        XCTAssertGreaterThan(before, 0.01, "the fixture must actually shimmer, or this proves nothing")
        XCTAssertLessThan(after, before * 0.5,
                          "shimmer \(after) is not materially below the input's \(before) — A92 regressed")
    }

    /// THE PRICE, BOUNDED — AT THE DIAL'S TRACKING END. With the speed channel off (device-measured: replay
    /// shimmer moves at motion speed, so a speed channel drowns the floor dial — build 2417's marker-diag),
    /// tracking is no longer free; it is what the TOP of the Feel dial buys. This pins that the top end
    /// genuinely delivers it: a quarter face width of trailing at steady state on a 3-widths-per-second walk.
    /// At the calm end the same walk deliberately trails much further — that trade IS the dial, and the
    /// at-rest tests above cover the calm end's virtue.
    func test_genuineMotion_isTrackedWithBoundedLag_atTheDialsTrackingEnd() {
        let before = MarkerSmoothingTuning.shared.floor
        defer { MarkerSmoothingTuning.shared.floor = before }
        MarkerSmoothingTuning.shared.floor = 2.5   // the FeelSlider's top

        let smoother = TrackMarkerSmoother()
        let raw = ramping(40)
        let drawn = drive(smoother, id: UUID(), boxes: raw)
        // Steady state: the back half, once the low-pass has converged onto the ramp.
        for i in 20..<raw.count {
            let trailing = Double(raw[i].midX - drawn[i].midX) / Double(raw[i].width)
            XCTAssertLessThan(trailing, 0.25,
                              "the marker trails \(trailing) face widths at sample \(i) — the dial's top " +
                              "end no longer tracks; its range has drifted below the tracking regime")
            XCTAssertGreaterThan(trailing, -0.05, "the marker must never LEAD its subject")
        }
        // And it genuinely arrives. 0.90 is deliberately loose — this assertion's job is "keeps up", not
        // "reproduces the exact tunables".
        let travelled = Double(drawn[drawn.count - 1].midX - drawn[0].midX)
        let real = Double(raw[raw.count - 1].midX - raw[0].midX)
        XCTAssertGreaterThan(travelled / real, 0.90, "the marker did not keep up with the walk at all")
    }

    /// IDEMPOTENT IN THE TIMESTAMP. SwiftUI re-evaluates a body freely, so the same tick genuinely arrives
    /// more than once. Feeding it twice must not smooth twice — otherwise the drawn position depends on how
    /// often the view happened to redraw.
    func test_repeatedTimestamp_doesNotSmoothTwice() {
        let id = UUID()
        let a = TrackMarkerSmoother()
        let b = TrackMarkerSmoother()
        let boxes = shimmering(6)
        var once: CGRect = .zero
        var twice: CGRect = .zero
        for (i, box) in boxes.enumerated() {
            let t = Double(i) * step
            once = a.smoothed([face(id, box)], seconds: t)[0].rect
            _ = b.smoothed([face(id, box)], seconds: t)
            twice = b.smoothed([face(id, box)], seconds: t)[0].rect
        }
        XCTAssertEqual(once, twice, "a second evaluation of the same tick moved the marker")
    }

    /// A RESET IS A CLEAN SLATE. After it, the next sample snaps onto the face rather than crawling from
    /// wherever the old playhead had walked the filter to.
    func test_reset_clearsStateSoTheNextSampleSnaps() {
        let smoother = TrackMarkerSmoother()
        let id = UUID()
        _ = drive(smoother, id: id, boxes: ramping(20))
        XCTAssertTrue(smoother.isSeeded)

        smoother.reset()
        XCTAssertFalse(smoother.isSeeded)

        // The far side of a seek: a box nowhere near where the filter was left.
        let elsewhere = CGRect(x: 900, y: 700, width: 40, height: 40)
        let drawn = smoother.smoothed([face(id, elsewhere)], seconds: 5)[0].rect
        XCTAssertEqual(drawn, elsewhere, "a reset filter must not smear across the jump")
    }

    /// WITHOUT the reset, the same jump smears — the assertion that gives the reset tests their meaning.
    /// Measured on the device dump, a loop restart with no reset puts the marker up to 0.86 face widths off.
    func test_withoutAReset_aJumpSmears() {
        let smoother = TrackMarkerSmoother()
        let id = UUID()
        _ = drive(smoother, id: id, boxes: ramping(20))
        let elsewhere = CGRect(x: 900, y: 700, width: 40, height: 40)
        // Same timestep as a normal tick, so this is the honest "the playhead jumped and nobody said so".
        let drawn = smoother.smoothed([face(id, elsewhere)], seconds: 20 * step)[0].rect
        XCTAssertNotEqual(drawn, elsewhere)
        XCTAssertGreaterThan(Double(elsewhere.midX - drawn.midX) / 40, 0.5,
                             "the un-reset case must be visibly wrong, or the reset tests prove nothing")
    }

    /// TWO PEOPLE, TWO FILTERS. A track crossing the frame must not drag a still track's marker with it.
    /// This is the failure the naive spelling — smoothing "the boxes" positionally — would produce, because
    /// `faces(onFrame:)` returns them in track order and a track ending mid-clip re-indexes everyone after it.
    func test_tracksAreFilteredIndependently() {
        let smoother = TrackMarkerSmoother()
        let mover = UUID()
        let still = UUID()
        let anchor = CGRect(x: 500, y: 500, width: 40, height: 40)
        var last: CGRect = .zero
        for (i, box) in ramping(30).enumerated() {
            let out = smoother.smoothed([face(mover, box), face(still, anchor)], seconds: Double(i) * step)
            last = try! XCTUnwrap(out.first { $0.id == still }).rect
        }
        XCTAssertEqual(last.midX, anchor.midX, accuracy: 0.001,
                       "the still track inherited the mover's momentum — the filters are not per-track")
        XCTAssertEqual(last.midY, anchor.midY, accuracy: 0.001)
    }

    /// A BLINK IN THE DETECTOR KEEPS ITS SMOOTHING. Ordinary dropouts in the device data are 2 to 4 frames
    /// (at most 0.13 s), well inside the re-seed window, so the marker must resume rather than snap.
    func test_briefDropout_resumesTheSameFilter() {
        let smoother = TrackMarkerSmoother()
        let id = UUID()
        let raw = ramping(20)
        for (i, box) in raw.enumerated() {
            _ = smoother.smoothed([face(id, box)], seconds: Double(i) * step)
        }
        // Three frames with the track absent, then it returns where the ramp would have put it.
        for i in 20..<23 { _ = smoother.smoothed([], seconds: Double(i) * step) }
        let returning = CGRect(x: 100 + 23 * 4, y: 100, width: 40, height: 40)
        let drawn = smoother.smoothed([face(id, returning)], seconds: 23 * step)[0].rect
        XCTAssertNotEqual(drawn, returning,
                          "a 0.1 s blink must not re-seed — the marker should still be smoothed")
    }

    /// A REAL RE-ACQUISITION STARTS CLEAN. The one genuine gap in the device data is 1.33 s; a person who
    /// left and came back may be anywhere, so resuming their old filter would smear the marker across the room.
    func test_longAbsence_reseedsAndForgets() {
        let smoother = TrackMarkerSmoother()
        let id = UUID()
        _ = drive(smoother, id: id, boxes: ramping(20))
        XCTAssertTrue(smoother.isSeeded)

        // Past `reseedAfterAbsence` with the track off screen: it is forgotten outright.
        _ = smoother.smoothed([], seconds: 20 * step + TrackMarkerSmoothing.reseedAfterAbsence + 0.1)
        XCTAssertFalse(smoother.isSeeded, "an absent track must age out rather than accumulate")

        let elsewhere = CGRect(x: 900, y: 700, width: 40, height: 40)
        let drawn = smoother.smoothed([face(id, elsewhere)],
                                      seconds: 20 * step + TrackMarkerSmoothing.reseedAfterAbsence + 0.2)[0].rect
        XCTAssertEqual(drawn, elsewhere, "a re-acquired track must snap on, not crawl from where it left")
    }

    /// A face with no track id has no key, so it passes through rather than being merged with another.
    func test_untrackedFace_passesThroughUnsmoothed() {
        let smoother = TrackMarkerSmoother()
        let raw = CGRect(x: 3, y: 4, width: 5, height: 6)
        let out = smoother.smoothed(
            [FaceRecord(id: nil, rect: raw, isMatch: false, isHidden: true, source: "manual", shape: "rect")],
            seconds: 1)
        XCTAssertEqual(out[0].rect, raw)
        XCTAssertFalse(smoother.isSeeded, "an id-less face must not create filter state")
    }

    /// A non-finite playhead is not a time. Pass through rather than poison every filter with a NaN.
    func test_nonFiniteSeconds_passesThrough() {
        let smoother = TrackMarkerSmoother()
        let raw = CGRect(x: 1, y: 2, width: 3, height: 4)
        XCTAssertEqual(smoother.smoothed([face(UUID(), raw)], seconds: .nan)[0].rect, raw)
    }

    // MARK: - the reset events, on the controller that owns them

    /// RESET 2 — every seek and every scrub. Asserted with NO player attached, which is exactly why the reset
    /// sits above `seek`'s player guard: the behaviour is unconditional and therefore provable off-device.
    func test_seek_resetsTheSmoother() {
        let controller = EmbeddedRenderMovieController()
        _ = controller.markerSmoother.smoothed([face(UUID(), CGRect(x: 0, y: 0, width: 40, height: 40))],
                                               seconds: 0)
        XCTAssertTrue(controller.markerSmoother.isSeeded)
        controller.seek(to: 1.5)
        XCTAssertFalse(controller.markerSmoother.isSeeded,
                       "a seek left the old filter in place — the marker will smear across the jump")
    }

    /// RESET 4 — surface teardown. Also RESET 1 by construction, since `load` tears down before it loads
    /// (pinned separately below, because that ordering is what makes the load case free).
    func test_tearDown_resetsTheSmoother() {
        let controller = EmbeddedRenderMovieController()
        _ = controller.markerSmoother.smoothed([face(UUID(), CGRect(x: 0, y: 0, width: 40, height: 40))],
                                               seconds: 0)
        XCTAssertTrue(controller.markerSmoother.isSeeded)
        controller.tearDown()
        XCTAssertFalse(controller.markerSmoother.isSeeded)
    }

    // MARK: - the seams a unit test cannot reach, pinned on the source text

    /// A guard that cannot reach its subject fails loud. No silent fallback, no skip.
    private struct WiringGuardFailure: Error, CustomStringConvertible {
        let description: String
    }

    /// A file under `<repo>/ios/MyClick/…`, from this file's own compile-time path.
    private func source(_ components: String...) throws -> String {
        var url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // .../ios/MyClickTests/LightTable
            .deletingLastPathComponent()      // .../ios/MyClickTests
            .deletingLastPathComponent()      // .../ios
            .appendingPathComponent("MyClick")
        for component in components { url = url.appendingPathComponent(component) }
        let text = try XCTUnwrap(
            try? String(contentsOf: url, encoding: .utf8),
            "could not read \(url.path) — this guard asserts on the source text, so a missing source is a "
            + "failure, not a skip")
        XCTAssertFalse(text.isEmpty, "\(url.lastPathComponent) read as empty")
        return text
    }

    /// The body of the declaration whose line contains `marker`, from its opening `{` to the matching `}`.
    /// Brace-balanced rather than line-counted, so the guard does not drift as the code around it grows.
    private func body(containing marker: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: marker),
                                  "`\(marker)` is gone — the guard has lost its subject")
        let open = try XCTUnwrap(text.range(of: "{", range: start.lowerBound..<text.endIndex),
                                 "no opening brace after \(marker)")
        var depth = 0
        var index = open.lowerBound
        while index < text.endIndex {
            if text[index] == "{" { depth += 1 }
            if text[index] == "}" {
                depth -= 1
                if depth == 0 { return String(text[text.index(after: open.lowerBound)..<index]) }
            }
            index = text.index(after: index)
        }
        throw WiringGuardFailure(description: "unbalanced braces after \(marker)")
    }

    /// Drop `//` comments so the guard asserts on CODE, not on prose. Every body under test carries long notes
    /// that name the very symbol being asserted present, and a guard that cannot tell an explanation from a
    /// call is a guard that passes for the wrong reason.
    private func codeOnly(_ body: String) -> String {
        body.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                guard let comment = line.range(of: "//") else { return String(line) }
                return String(line[line.startIndex..<comment.lowerBound])
            }
            .joined(separator: "\n")
    }

    /// RESET 3 — THE LOOP RESTART, and the one that needs a guard. It wraps the playhead with no user
    /// involved and it seeks the PLAYER directly rather than through `seek(to:)`, so it does not inherit that
    /// method's reset. It only exists once a real movie is loaded, which a unit test cannot do, so the wiring
    /// is pinned here instead.
    func test_loopRestart_resetsTheSmoother() throws {
        let text = try source("Review", "LightTable", "EmbeddedRenderMovieSurface.swift")
        let observer = try codeOnly(body(containing: "forName: .AVPlayerItemDidPlayToEndTime", in: text))
        XCTAssertTrue(observer.contains("markerSmoother.reset()"),
                      "the loop-restart observer does not reset the smoother — every loop will smear its "
                      + "markers across the wrap, unprompted, forever")
    }

    /// RESET 1 — a new asset. Free ONLY because `load` tears down first; if that ordering ever changes, the
    /// behavioural teardown test above stops covering the load case and this is what says so.
    func test_load_tearsDownFirstSoTheSmootherIsReset() throws {
        let text = try source("Review", "LightTable", "EmbeddedRenderMovieSurface.swift")
        let load = try codeOnly(body(containing: "func load(url: URL", in: text))
        XCTAssertTrue(load.contains("tearDown("),
                      "`load` no longer tears down — a re-render of the SAME frame carries the SAME track ids, "
                      + "so every filter would resume from where the superseded movie left it")
        let teardown = try codeOnly(body(containing: "func tearDown(deleteTemp", in: text))
        XCTAssertTrue(teardown.contains("markerSmoother.reset()"))
    }

    /// THE LOUPE'S HALF OF THE WIRING. `displayFaces` is a private computed property read from inside a
    /// SwiftUI body, so it cannot be invoked here — but a revert that drops the smoothing from the loupe while
    /// leaving the strip smoothed is exactly the shape of drift this codebase has shipped before (A36), and it
    /// would be invisible to every behavioural test in this file.
    func test_loupeDisplayFaces_goesThroughTheSurfaceSmoother() throws {
        let text = try source("Review", "LightTable", "LightTableInspectEditor.swift")
        let displayFaces = try codeOnly(body(containing: "private var displayFaces:", in: text))
        XCTAssertTrue(displayFaces.contains("markerSmoother.smoothed("),
                      "the loupe draws unsmoothed track boxes — A92 is half-reverted")
        XCTAssertTrue(displayFaces.contains("surface.currentSeconds"),
                      "the loupe's smoothing must be driven by the surface playhead, not a frame index")
    }

    // MARK: - the strip's half, behaviourally

    private func timeline(_ id: UUID) -> VideoTrackTimeline {
        // A subject moving 20pt per frame across ten frames of a 200x200 movie.
        let observations = (0..<10).map { i in
            VideoTrackObservation(frameIndex: i,
                                  rect: CGRect(x: CGFloat(i) * 12, y: 0, width: 40, height: 40),
                                  isMatch: false, similarity: 0, personID: nil, personName: nil,
                                  associationAmbiguous: false)
        }
        return VideoTrackTimeline(tracks: [VideoTrack(id: id, observations: observations,
                                                      personID: nil, personName: nil, verdict: .obscure)])
    }

    private func surface(at seconds: Double) -> StripTrackMarkers.Surface {
        StripTrackMarkers.Surface(nativeVideoSize: CGSize(width: 200, height: 200),
                                  preferredTransform: .identity, currentSeconds: seconds,
                                  durationSeconds: 1, movieTiming: nil)
    }

    /// A SMOOTHER CHANGES WHAT THE STRIP DRAWS, and nil leaves it exactly as it was. The nil arm matters as
    /// much as the other: stills, Live Photos and parked clips pass nil, and their markers must stay
    /// byte-identical to the sealed boxes.
    func test_stripFaces_smoothWithASmootherAndAreVerbatimWithout() {
        // At the dial's TRACKING end, so the bounded-trail assertion stays meaningful: with the speed
        // channel off, trail magnitude at the calm end is the dial's own trade and is pinned by the
        // dedicated dial tests, not here. This test's job is the WIRING: smoothed differs, nil is verbatim.
        let beforeFloor = MarkerSmoothingTuning.shared.floor
        defer { MarkerSmoothingTuning.shared.floor = beforeFloor }
        MarkerSmoothingTuning.shared.floor = 2.5

        let id = UUID()
        let line = timeline(id)
        let size = CGSize(width: 200, height: 200)
        let smoother = TrackMarkerSmoother()

        var smoothedLast = CGRect.zero
        var rawLast = CGRect.zero
        for i in 0..<10 {
            let seconds = Double(i) / 10
            smoothedLast = StripTrackMarkers.faces(posterFaces: [], timeline: line,
                                                   surface: surface(at: seconds), posterPixelSize: size,
                                                   smoother: smoother)[0].rect
            rawLast = StripTrackMarkers.faces(posterFaces: [], timeline: line,
                                              surface: surface(at: seconds), posterPixelSize: size,
                                              smoother: nil)[0].rect
        }
        XCTAssertEqual(rawLast, CGRect(x: 108, y: 0, width: 40, height: 40),
                       "the nil arm must draw the sealed box verbatim")
        XCTAssertNotEqual(smoothedLast, rawLast, "the smoother arm drew the raw box — it is not wired in")
        XCTAssertLessThan(smoothedLast.midX, rawLast.midX, "a smoothed marker trails, it never leads")
        XCTAssertGreaterThan(Double(smoothedLast.midX), Double(rawLast.midX) - 0.25 * 40,
                             "the strip marker trails by more than a quarter face width — over-smoothed")
    }

    /// DISPLAY ONLY. The sealed timeline is the authority for every verdict and every baked-in blur; the
    /// smoothing must be provably invisible to it. Same timeline object, before and after a full playthrough.
    func test_smoothing_neverTouchesTheSealedTimeline() {
        let id = UUID()
        let line = timeline(id)
        let size = CGSize(width: 200, height: 200)
        let smoother = TrackMarkerSmoother()
        let sealedBefore = line.faces(onFrame: 9, nativeSize: size, transform: .identity)

        for i in 0..<10 {
            _ = StripTrackMarkers.faces(posterFaces: [], timeline: line, surface: surface(at: Double(i) / 10),
                                        posterPixelSize: size, smoother: smoother)
        }

        let sealedAfter = line.faces(onFrame: 9, nativeSize: size, transform: .identity)
        XCTAssertEqual(sealedBefore, sealedAfter)
        XCTAssertEqual(sealedAfter[0].rect, CGRect(x: 108, y: 0, width: 40, height: 40),
                       "the sealed observation must still read exactly as Pass 1 wrote it")
    }

    // MARK: - the Feel dial (A-T95/96 repair)

    /// The dial exists because the viewfinder's floor failed Carl's eye at rest (A-T95/96, build 2584).
    /// The floor must flow from the shared tuning into the params every tick reads — and moving it must
    /// leave the VIEWFINDER's own set untouched, which is the whole shape of the fix.
    func test_feelDial_floorFlowsThroughAndViewfinderIsUntouched() {
        let before = MarkerSmoothingTuning.shared.floor
        defer { MarkerSmoothingTuning.shared.floor = before }

        MarkerSmoothingTuning.shared.floor = 0.11
        XCTAssertEqual(TrackMarkerSmoothing.params.minCutoff, 0.11, accuracy: 0.0001,
                       "the dial must reach the params the smoother actually runs at")
        XCTAssertEqual(MarkerSmoothingTuning.defaultFloor, 1.25, accuracy: 0.0001,
                       "the shipped default is Carl's on-glass pick (build 2418, 2026-08-14) — a drift " +
                       "here is someone retuning his verdict from a desk")
        XCTAssertEqual(TrackMarkerSmoothing.params.beta, 0,
                       "replay runs WITHOUT the speed channel — device-measured (marker-diag, build 2417): " +
                       "sealed-box shimmer moves at ~1,000px/s, so any beta drowns the floor dial entirely")
    }

    /// A lower floor smooths harder at rest: same jittery input, less residual wobble. This pins the dial's
    /// direction (LOWER IS CALMER) behaviourally, so a sign slip in the wiring cannot survive.
    func test_feelDial_lowerFloorIsCalmerAtRest() {
        let before = MarkerSmoothingTuning.shared.floor
        defer { MarkerSmoothingTuning.shared.floor = before }

        /// Total path length of the drawn centre across a jittery-but-stationary input at a given floor.
        func wobble(atFloor floor: Double) -> CGFloat {
            MarkerSmoothingTuning.shared.floor = floor
            var state: TrackMarkerSmoothing.TrackState?
            var previous: CGFloat?
            var travelled: CGFloat = 0
            for i in 0..<60 {
                // +-1pt alternating shimmer around a fixed 40pt box — a still face as the detector sees it.
                let jitter: CGFloat = (i % 2 == 0) ? 1 : -1
                let raw = CGRect(x: 100 + jitter, y: 50, width: 40, height: 40)
                let next = TrackMarkerSmoothing.advance(state: state, to: raw, seconds: Double(i) / 30.0)
                state = next
                if let p = previous { travelled += abs(next.box.midX - p) }
                previous = next.box.midX
            }
            return travelled
        }

        let atDefault = wobble(atFloor: MarkerSmoothingTuning.defaultFloor)
        let lowered = wobble(atFloor: 0.1)
        XCTAssertLessThan(lowered, atDefault * 0.6,
                          "dropping the floor from \(MarkerSmoothingTuning.defaultFloor) to 0.1 must cut " +
                          "at-rest wobble substantially — the dial's direction is wrong or it is not wired in")
    }

    /// THE DEVICE DEFECT ITSELF, AS A REGRESSION PIN (build 2417, marker-diag.txt). The sealed boxes of a
    /// still face step 27-50px per sample — shimmer at motion speed. With any speed channel (beta > 0) the
    /// filter reads that as genuine motion, opens to 20-30Hz, and the ENTIRE floor dial becomes a rounding
    /// error — Carl slid 0.05 to 0.5 on glass, "truly identical". This test replays that regime with runs
    /// (direction persisting a few frames, as real detector noise does) and asserts the dial STILL bites
    /// hard. It fails if anyone restores a beta for replay without solving the shimmer-velocity problem.
    func test_feelDial_bitesAtDeviceMeasuredShimmerMagnitude() {
        let before = MarkerSmoothingTuning.shared.floor
        defer { MarkerSmoothingTuning.shared.floor = before }

        /// Wobble under the MEASURED regime: ~40px amplitude, direction persisting ~2.5 frames.
        func wobble(atFloor floor: Double) -> CGFloat {
            MarkerSmoothingTuning.shared.floor = floor
            var state: TrackMarkerSmoothing.TrackState?
            var previous: CGFloat?
            var travelled: CGFloat = 0
            var direction: CGFloat = 1
            for i in 0..<120 {
                if i % 3 == 0 { direction = -direction }   // runs, not sign-alternation — runs feed a speed channel
                let raw = CGRect(x: 1000 + direction * 40, y: 500, width: 300, height: 300)
                let next = TrackMarkerSmoothing.advance(state: state, to: raw, seconds: Double(i) / 30.0)
                state = next
                if let p = previous { travelled += abs(next.box.midX - p) }
                previous = next.box.midX
            }
            return travelled
        }

        let top = wobble(atFloor: 2.5)
        let bottom = wobble(atFloor: 0.05)
        XCTAssertLessThan(bottom, top * 0.35,
                          "bottom-of-dial must visibly out-calm top-of-dial at device-measured shimmer — " +
                          "if this fails, a speed channel is back and the dial is decorative again")
    }

    // MARK: - the marker instrument's per-track section (G6)

    #if MYCLICK_DEVELOPER
    /// G6 — the MKSW section: per-track box width beside per-track step, so the aggregate rawStep can be
    /// read in FACE WIDTHS per track. The diag state is deliberately private and its flush is wall-clock
    /// gated at 2 seconds, so this test takes the only honest seam there is: it drives a real smoother
    /// across that gate and reads the file the instrument writes — the same artefact the device recipe
    /// retrieves. The 2-second sleep is the price of not adding an injectable clock to a diag-only path.
    func test_markerDiag_writesPerTrackWidthSection() throws {
        let dir = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        let url = dir.appendingPathComponent("marker-diag.txt")
        try? FileManager.default.removeItem(at: url)

        let smoother = TrackMarkerSmoother()
        let mover = UUID()      // 40pt wide, stepping 1px per tick
        let still = UUID()      // 80pt wide, not moving at all
        for i in 0..<5 {
            _ = smoother.smoothed(
                [face(mover, CGRect(x: 100 + CGFloat(i), y: 100, width: 40, height: 40)),
                 face(still, CGRect(x: 500, y: 500, width: 80, height: 80))],
                seconds: Double(i) * step)
        }
        Thread.sleep(forTimeInterval: 2.05)   // cross the flush gate
        _ = smoother.smoothed(
            [face(mover, CGRect(x: 105, y: 100, width: 40, height: 40)),
             face(still, CGRect(x: 500, y: 500, width: 80, height: 80))],
            seconds: 5 * step)

        let text = try XCTUnwrap(try? String(contentsOf: url, encoding: .utf8),
                                 "the instrument flushed nothing — the diag file was never written")
        let mksw = try XCTUnwrap(text.split(separator: "\n").last { $0.hasPrefix("MKSW[inst=") },
                                 "no MKSW section follows the MKS line")
        XCTAssertTrue(mksw.contains("shown=2/2"), "both tracks were sampled, both must print: \(mksw)")
        XCTAssertTrue(mksw.contains(String(mover.uuidString.prefix(4))),
                      "the mover's id4 is missing from \(mksw)")
        XCTAssertTrue(mksw.contains(String(still.uuidString.prefix(4))),
                      "the still track's id4 is missing from \(mksw)")
        // The width statistics are the point of G6: each track's own box width, not a shared value.
        XCTAssertTrue(mksw.contains("w=40.0(40.0-40.0)"),
                      "the 40pt track's width stats are wrong or missing: \(mksw)")
        XCTAssertTrue(mksw.contains("w=80.0(80.0-80.0)"),
                      "the 80pt track's width stats are wrong or missing: \(mksw)")
        // The still track took 5 samples but never stepped: width n and step n are independent.
        XCTAssertTrue(mksw.contains("step=0.00 r=0.000 n=5"),
                      "the still track must show zero step over five step samples: \(mksw)")
    }
    #endif
}
