import XCTest
import CoreGraphics
@testable import MyClick

/// THE FILM STRIP'S PLAYING-FRAME FACE MARKERS (`StripTrackMarkers`).
///
/// THE DEFECT THESE LOCK OUT, device build 2003: "they don't track on the filmstrip level, but if I zoom in to
/// the loupe level, they do track". The loupe was wired to the playing clock; every strip call site passed the
/// static persisted poster set, so a strip marker sat pinned to its poster box while the movie played
/// underneath it and the baked-in blur moved away from it.
///
/// WHY THE TEST LIVES HERE AND NOT ON `VideoTrackTimeline`. The timeline math is already covered
/// (`VideoShowAnywayScrubTests` exercises `nearestFrameIndex` and `faces(onFrame:)`), and no timeline test
/// could ever have caught this — the strip simply never CALLED that API. This was a wiring defect, so these
/// assert the wiring seam: that the strip's face set is derived from the PLAYING TIME rather than the poster
/// set, and that the movie -> poster rescale is applied on the way out.
///
/// THE RESIDUAL GAP THIS FILE USED TO RECORD — "reverting the call sites to `frame.faces` would leave this file
/// green; only a device can close that half" — WAS NOT HYPOTHETICAL, and it cost the strip its face menu. A July
/// commit repointed the DRAWING at this decision and left both of the plate's hit-tests on `frame.faces`, so
/// from then on the strip drew one face set and hit-tested another; a tap on a moving clip's marker matched
/// nothing and fell through to play/pause (A36, device build 2259). This file stayed green throughout.
///
/// That half is now closed — not by a device, but structurally. `StripPlateTapTargetTests` reads
/// `LightTableView.swift` and asserts that `plate` draws `plateFaces` on every picture branch and that the tap
/// handler hit-tests the same call and never `frame.faces`. It proves the code still says what the fix says; it
/// does not prove a marker lands on a face on a phone. `StripTrackMarkers` remains the decision, and these
/// remain the proof of the decision.
///
/// What is genuinely still device-only: a real Live Photo cannot be produced on a simulator at all. Same honest
/// limit `TrackMarkerTapRouterTests` documents for the loupe's tap routing.
@MainActor
final class StripTrackMarkerTests: XCTestCase {

    // MARK: - fixtures

    private func obs(frame: Int, rect: CGRect) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: rect, isMatch: false, similarity: 0,
                              personID: nil, personName: nil, associationAmbiguous: false)
    }

    /// A subject that MOVES: box at x=0 on frame 0, x=100 on frame 10. If markers track the clock, the
    /// resolved rect changes with time; if they are pinned to the poster, it never does.
    private func movingTrack() -> (VideoTrackTimeline, UUID) {
        let id = UUID()
        let track = VideoTrack(
            id: id,
            observations: [
                obs(frame: 0, rect: CGRect(x: 0, y: 0, width: 40, height: 40)),
                obs(frame: 10, rect: CGRect(x: 100, y: 60, width: 40, height: 40)),
            ],
            personID: nil, personName: nil, verdict: .obscure)
        return (VideoTrackTimeline(tracks: [track]), id)
    }

    /// A 200x200 movie, upright, 2 seconds long. No measured movie truth: these fixtures predate the A39
    /// mapping and exercise the documented proportional fallback, where observed frames ARE the movie's
    /// frames — `VideoMarkerMovieTruthTests` covers the truth-carrying arms.
    private func surface(at seconds: Double,
                         native: CGSize = CGSize(width: 200, height: 200),
                         transform: CGAffineTransform = .identity,
                         duration: Double = 2) -> StripTrackMarkers.Surface {
        StripTrackMarkers.Surface(nativeVideoSize: native, preferredTransform: transform,
                                  currentSeconds: seconds, durationSeconds: duration,
                                  movieTiming: nil)
    }

    private func posterFace(id: UUID?, rect: CGRect, source: String = "detected") -> FaceRecord {
        FaceRecord(id: id, rect: rect, isMatch: false, isHidden: true, source: source, shape: "rect")
    }

    // MARK: - the wiring law: the face set follows the CLOCK, not the poster

    /// THE HEADLINE ASSERTION. Same frame, same poster set, two different playback times -> two different
    /// marker rects. This is the assertion that goes red if the call sites are reverted to `frame.faces`.
    func test_faceSet_followsPlaybackTime_notTheStaticPosterSet() {
        let (timeline, trackID) = movingTrack()
        // The poster set is deliberately WRONG for mid-clip: it holds the frame-0 box, which is exactly what
        // the strip used to draw for the whole clip.
        let poster = [posterFace(id: trackID, rect: CGRect(x: 0, y: 0, width: 40, height: 40))]
        let size = CGSize(width: 200, height: 200)   // poster == movie extent: isolate time from geometry

        let atStart = StripTrackMarkers.faces(posterFaces: poster, timeline: timeline,
                                              surface: surface(at: 0), posterPixelSize: size,
                                              smoother: nil)
        let atEnd = StripTrackMarkers.faces(posterFaces: poster, timeline: timeline,
                                            surface: surface(at: 2), posterPixelSize: size,
                                            smoother: nil)

        XCTAssertEqual(atStart.count, 1)
        XCTAssertEqual(atEnd.count, 1)
        XCTAssertEqual(atStart[0].rect, CGRect(x: 0, y: 0, width: 40, height: 40))
        XCTAssertEqual(atEnd[0].rect, CGRect(x: 100, y: 60, width: 40, height: 40),
                       "the marker must move to the frame the movie is showing")
        XCTAssertNotEqual(atStart[0].rect, atEnd[0].rect,
                          "a marker that reads the same at t=0 and t=end is pinned to the poster — the defect")
    }

    /// A MARKER DRAWS WHEREVER THE BLUR DOES (A93 — this replaced "vanish, not freeze"). Frame 5 sits
    /// inside an obscure track's interior gap: the render has HELD a blur there since A67, so the marker
    /// holds with it — the blink on real clips (detection cadence + gaps to ~11 frames) made markers
    /// invisible for most of a clip's timeline and untappable in practice, while the blur they describe
    /// was on screen the whole time. The held marker rides the strip seam end to end here: hidden,
    /// identity-less, carrying the track id the tap menus resolve by.
    func test_trackMarkerHoldsWithTheBlur_onAFrameWithNoObservation() {
        let (timeline, id) = movingTrack()
        // Frame 5 sits between the two observations — the blur is held there, so the marker is too.
        let mid = StripTrackMarkers.faces(posterFaces: [], timeline: timeline,
                                          surface: surface(at: 1),
                                          posterPixelSize: CGSize(width: 200, height: 200),
                                          smoother: nil)
        XCTAssertEqual(mid.count, 1, "the blur is held on this frame — its marker must be drawn with it")
        XCTAssertEqual(mid[0].id, id, "held markers keep the track id, which is what makes them tappable")
        XCTAssertTrue(mid[0].isHidden, "a held marker exists because something is obscured")
        XCTAssertEqual(mid[0].rect, CGRect(x: 0, y: 0, width: 40, height: 40),
                       "the held rect is the previous observation's box verbatim, as the blur's own law states")
    }

    // MARK: - the movie -> poster rescale (the Live Photo case)

    /// THE LOAD-BEARING SUBTLETY. Track boxes come back in MOVIE extent; `StripMarkerLayer` measures in POSTER
    /// extent. On a plain video the two coincide and a missing rescale looks fine — this is the Live Photo,
    /// where `VideoRenderWorker.renderMovie` seals a full-res shutter still as the poster while the timeline
    /// stays in movie space. Poster 400x400 over a 200x200 movie => every box must DOUBLE. Without the
    /// rescale the markers would be half-size and piled toward the top-left.
    func test_boxes_areRescaledFromMovieExtentIntoPosterExtent() {
        let (timeline, _) = movingTrack()
        let faces = StripTrackMarkers.faces(posterFaces: [], timeline: timeline,
                                            surface: surface(at: 2),
                                            posterPixelSize: CGSize(width: 400, height: 400),
                                            smoother: nil)
        XCTAssertEqual(faces.count, 1)
        XCTAssertEqual(faces[0].rect, CGRect(x: 200, y: 120, width: 80, height: 80),
                       "movie-space (100,60,40,40) at a 2x poster must land at (200,120,80,80)")
    }

    /// The rescale is per-AXIS, not one uniform factor — a non-square ratio must not smear the boxes.
    func test_rescale_isPerAxis() {
        let (timeline, _) = movingTrack()
        let faces = StripTrackMarkers.faces(posterFaces: [], timeline: timeline,
                                            surface: surface(at: 2),
                                            posterPixelSize: CGSize(width: 400, height: 200),
                                            smoother: nil)
        XCTAssertEqual(faces.count, 1)
        // sx = 2, sy = 1.
        XCTAssertEqual(faces[0].rect, CGRect(x: 200, y: 60, width: 80, height: 40))
    }

    /// A PORTRAIT clip: the movie's upright extent comes from naturalSize PUT THROUGH preferredTransform, so
    /// the rescale must divide by the ROTATED extent (200x400 upright from a 400x200 native), not the raw
    /// naturalSize. Getting this wrong is the 90-degree mismatch the loupe's doc block warns about.
    func test_rescale_measuresTheUprightMovieExtent_notRawNaturalSize() {
        let id = UUID()
        let track = VideoTrack(id: id,
                               observations: [obs(frame: 0, rect: CGRect(x: 0, y: 0, width: 40, height: 20))],
                               personID: nil, personName: nil, verdict: .obscure)
        let timeline = VideoTrackTimeline(tracks: [track])
        let native = CGSize(width: 400, height: 200)
        let rotate = CGAffineTransform(rotationAngle: .pi / 2)
        // Upright extent is 200 wide x 400 tall; a poster of exactly that size needs NO rescale.
        let upright = VideoTrackTimeline.displaySize(nativeSize: native, transform: rotate)
        XCTAssertEqual(upright.width, 200, accuracy: 0.001)
        XCTAssertEqual(upright.height, 400, accuracy: 0.001)

        let faces = StripTrackMarkers.faces(posterFaces: [], timeline: timeline,
                                            surface: surface(at: 0, native: native, transform: rotate),
                                            posterPixelSize: upright,
                                            smoother: nil)
        let expected = timeline.faces(onFrame: 0, nativeSize: native, transform: rotate)
        XCTAssertEqual(faces.count, 1)
        XCTAssertEqual(faces[0].rect.minX, expected[0].rect.minX, accuracy: 0.001)
        XCTAssertEqual(faces[0].rect.minY, expected[0].rect.minY, accuracy: 0.001)
        XCTAssertEqual(faces[0].rect.width, expected[0].rect.width, accuracy: 0.001)
        XCTAssertEqual(faces[0].rect.height, expected[0].rect.height, accuracy: 0.001)
    }

    // MARK: - the non-track faces survive playback

    /// A user's MANUAL MASK is a static box burned into every frame of the render. It has no track, so it is
    /// absent from `faces(onFrame:)` — dropping it would make the mask blink out of existence the moment the
    /// movie starts playing. It is already poster-space, so it must pass through UNSCALED even when the track
    /// boxes are being rescaled around it.
    func test_manualMask_survivesPlayback_andIsNotRescaled() {
        let (timeline, trackID) = movingTrack()
        let manualID = UUID()
        let poster = [
            posterFace(id: trackID, rect: CGRect(x: 0, y: 0, width: 40, height: 40)),
            posterFace(id: manualID, rect: CGRect(x: 300, y: 300, width: 50, height: 50), source: "manual"),
        ]
        let faces = StripTrackMarkers.faces(posterFaces: poster, timeline: timeline,
                                            surface: surface(at: 2),
                                            posterPixelSize: CGSize(width: 400, height: 400),
                                            smoother: nil)
        XCTAssertEqual(faces.count, 2, "the track box for this frame, plus the manual mask")
        let manual = faces.first { $0.id == manualID }
        XCTAssertNotNil(manual, "a manual mask must not disappear while the movie plays")
        XCTAssertEqual(manual?.rect, CGRect(x: 300, y: 300, width: 50, height: 50),
                       "already poster-space — the movie->poster rescale must not be applied twice")
        XCTAssertEqual(manual?.source, "manual")
        // The stale POSTER copy of the tracked face must be gone — it is superseded by the live track box.
        XCTAssertEqual(faces.filter { $0.id == trackID }.count, 1)
        XCTAssertEqual(faces.first { $0.id == trackID }?.rect,
                       CGRect(x: 200, y: 120, width: 80, height: 80))
    }

    /// A legacy face with no id at all cannot be matched to a track, so it is kept rather than silently
    /// dropped — same fail-open-for-display posture as the manual mask above.
    func test_idlessLegacyFace_isKept() {
        let (timeline, _) = movingTrack()
        let faces = StripTrackMarkers.faces(
            posterFaces: [posterFace(id: nil, rect: CGRect(x: 5, y: 5, width: 10, height: 10))],
            timeline: timeline, surface: surface(at: 2),
            posterPixelSize: CGSize(width: 200, height: 200),
            smoother: nil)
        XCTAssertEqual(faces.count, 2)
        XCTAssertTrue(faces.contains { $0.rect == CGRect(x: 5, y: 5, width: 10, height: 10) })
    }

    // MARK: - the honest fallbacks (never a guess)

    /// No driving surface = the static poster is what is drawn, so the poster's own faces are correct. This is
    /// every still plate, every idle Live plate, and every off-centre neighbour.
    func test_noDrivingSurface_drawsThePosterSet() {
        let (timeline, trackID) = movingTrack()
        let poster = [posterFace(id: trackID, rect: CGRect(x: 7, y: 7, width: 11, height: 11))]
        let faces = StripTrackMarkers.faces(posterFaces: poster, timeline: timeline, surface: nil,
                                            posterPixelSize: CGSize(width: 200, height: 200),
                                            smoother: nil)
        XCTAssertEqual(faces, poster)
    }

    /// A legacy clip sealed before the timeline existed: fall back to today's poster markers, never to
    /// invented geometry.
    func test_noTimeline_drawsThePosterSet() {
        let poster = [posterFace(id: UUID(), rect: CGRect(x: 7, y: 7, width: 11, height: 11))]
        let faces = StripTrackMarkers.faces(posterFaces: poster, timeline: nil, surface: surface(at: 1),
                                            posterPixelSize: CGSize(width: 200, height: 200),
                                            smoother: nil)
        XCTAssertEqual(faces, poster)
    }

    /// THE ASYNC-LOAD WINDOW. For the handful of ticks between the surface going ready and its track load
    /// landing, `nativeVideoSize` is still zero. That zero also proves `durationSeconds` is still the
    /// 1-second placeholder (the controller assigns all three in one main-actor hop), so mapping a time
    /// against it would divide by a fabricated duration. Draw the poster set until it resolves.
    func test_zeroNativeVideoSize_drawsThePosterSet_ratherThanDividingByAPlaceholderDuration() {
        let (timeline, trackID) = movingTrack()
        let poster = [posterFace(id: trackID, rect: CGRect(x: 7, y: 7, width: 11, height: 11))]
        let faces = StripTrackMarkers.faces(
            posterFaces: poster, timeline: timeline,
            surface: surface(at: 1, native: .zero, duration: 1),
            posterPixelSize: CGSize(width: 200, height: 200),
            smoother: nil)
        XCTAssertEqual(faces, poster)
    }

    /// A poster with no measurable extent cannot be scaled INTO — guard rather than emit NaN rects.
    func test_zeroPosterExtent_drawsThePosterSet() {
        let (timeline, trackID) = movingTrack()
        let poster = [posterFace(id: trackID, rect: CGRect(x: 7, y: 7, width: 11, height: 11))]
        let faces = StripTrackMarkers.faces(posterFaces: poster, timeline: timeline,
                                            surface: surface(at: 1), posterPixelSize: .zero,
                                            smoother: nil)
        XCTAssertEqual(faces, poster)
    }

    /// An empty timeline holds no observations, so there is no frame to map a time onto. The poster set is
    /// also exactly what "no tracks + all extras" would produce, so this fallback is consistent, not special.
    func test_timelineWithNoObservations_drawsThePosterSet() {
        let poster = [posterFace(id: UUID(), rect: CGRect(x: 7, y: 7, width: 11, height: 11))]
        let faces = StripTrackMarkers.faces(posterFaces: poster, timeline: VideoTrackTimeline(tracks: []),
                                            surface: surface(at: 1),
                                            posterPixelSize: CGSize(width: 200, height: 200),
                                            smoother: nil)
        XCTAssertEqual(faces, poster)
    }

    /// DISPLAY ONLY: the resolver never mutates the caller's persisted face set. A track box is a per-frame
    /// projection; writing one back would corrupt the working copy with a rect true for exactly one frame.
    func test_posterSetIsNeverMutated() {
        let (timeline, trackID) = movingTrack()
        let poster = [posterFace(id: trackID, rect: CGRect(x: 0, y: 0, width: 40, height: 40))]
        _ = StripTrackMarkers.faces(posterFaces: poster, timeline: timeline, surface: surface(at: 2),
                                    posterPixelSize: CGSize(width: 400, height: 400),
                                    smoother: nil)
        XCTAssertEqual(poster[0].rect, CGRect(x: 0, y: 0, width: 40, height: 40))
    }
}
