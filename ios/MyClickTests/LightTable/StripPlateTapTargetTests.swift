import XCTest
import CoreGraphics
@testable import MyClick

/// THE FILM STRIP PLATE'S TAP (A36) — what it lands on, and which copy of the tapped face the menu is worded
/// from.
///
/// THE DEFECT THESE LOCK OUT, device build 2259: "tapping a face on the film strip starts the clip playing
/// instead of opening the menu". The plate DREW `stripFaces(drivenBy: stripVideoSurface)` — the current playback
/// frame's track boxes — and HIT-TESTED `frame.faces`, the static poster set. The two agree exactly while a clip
/// is paused on its poster frame and diverge the moment the subject moves; AN35 autoplays a focused clip, so the
/// movie had already drifted before a finger could land. The tap matched nothing, fell past the score-caption
/// band, and reached `StripVideoFocusPlayback.shouldToggleOnPlateTap` — the play/pause the user got instead.
///
/// TWO HALVES, AND THE SECOND ONE IS WHY THIS FILE EXISTS AT ALL. The DECISION is pure and is pinned below in
/// the usual way. The WIRING — which set the SwiftUI body actually passes — is not reachable from a unit test,
/// and `StripTrackMarkerTests` said so in as many words: "reverting the call sites to `frame.faces` would leave
/// this file green; only a device can close that half." That is exactly the revert that shipped, and it went
/// unnoticed for weeks because the comment sitting over the hit-test still claimed the two matched. So the
/// second half is closed here as a STRUCTURAL guard on the source text, the same instrument (and the same
/// honesty about its limit) as `CameraSessionAudioGraphWiringTests`: it proves the code still says what the fix
/// says. It does not prove the tap opens a menu on a phone. Only a phone does that.
@MainActor
final class StripPlateTapTargetTests: XCTestCase {

    // MARK: - fixtures

    private func obs(frame: Int, rect: CGRect) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: rect, isMatch: false, similarity: 0,
                              personID: nil, personName: nil, associationAmbiguous: false)
    }

    /// A subject that WALKS ACROSS THE PICTURE: box at (0,0) on frame 0, at (100,60) on frame 10. The two boxes
    /// do not overlap, so a point inside one is provably outside the other — which is what makes the divergence
    /// assertions below non-vacuous.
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

    /// A 200x200 movie, upright, 2 seconds long — poster extent equal, so geometry is isolated from time.
    /// No measured movie truth: observed frames are the movie's frames in this fixture, so the documented
    /// proportional fallback maps identically to the truth arms and the tap law is isolated from A39.
    private func surface(at seconds: Double) -> StripTrackMarkers.Surface {
        StripTrackMarkers.Surface(nativeVideoSize: CGSize(width: 200, height: 200),
                                  preferredTransform: .identity,
                                  currentSeconds: seconds, durationSeconds: 2,
                                  movieTiming: nil)
    }

    private func face(id: UUID?, rect: CGRect, source: String = "detected",
                      isMatch: Bool = false, isHidden: Bool = true,
                      name: String? = nil, similarity: Double? = nil,
                      isRemoved: Bool? = nil) -> FaceRecord {
        FaceRecord(id: id, rect: rect, isMatch: isMatch, isHidden: isHidden, source: source, shape: "rect",
                   name: name, isRemoved: isRemoved, similarity: similarity)
    }

    private static let posterSize = CGSize(width: 200, height: 200)

    /// A point well inside the frame-0 (poster) box, and one well inside the frame-10 (mid-clip) box.
    private static let posterPoint = CGPoint(x: 20, y: 20)
    private static let movedPoint = CGPoint(x: 120, y: 80)

    // MARK: - THE HEADLINE: the tap lands on the DRAWN box, and the two sets genuinely differ

    /// THE DIVERGENCE GUARD. Everything about A36 is in this one test.
    ///
    /// It builds the exact situation the device hit — a clip playing to the end, subject moved, poster set still
    /// holding the frame-0 box — and asserts BOTH directions against BOTH sets. The four assertions in the
    /// middle are the anti-vacuous half: they prove the poster set really would have answered the opposite, so a
    /// passing test cannot be a test that found nothing to disagree about.
    func test_tapResolvesAgainstTheDrawnSet_andThePosterSetWouldHaveAnsweredTheOpposite() {
        let (timeline, trackID) = movingTrack()
        let poster = [face(id: trackID, rect: CGRect(x: 0, y: 0, width: 40, height: 40))]

        // What the plate DRAWS at the end of the clip: the moved box.
        let drawn = StripTrackMarkers.faces(posterFaces: poster, timeline: timeline,
                                            surface: surface(at: 2), posterPixelSize: Self.posterSize,
                                            smoother: nil)
        XCTAssertEqual(drawn.count, 1)
        XCTAssertEqual(drawn[0].rect, CGRect(x: 100, y: 60, width: 40, height: 40),
                       "sanity: the drawn marker has moved with the movie")

        // THE FIX: the tap follows the drawn box.
        XCTAssertEqual(StripPlateTapTarget.detectedFace(atImagePoint: Self.movedPoint,
                                                        among: drawn, showMarkers: true)?.id,
                       trackID,
                       "a tap where the marker IS must open the menu")
        XCTAssertNil(StripPlateTapTarget.detectedFace(atImagePoint: Self.posterPoint,
                                                      among: drawn, showMarkers: true),
                     "a tap where the marker WAS must not — that is empty picture now")

        // THE DEFECT, spelled out. These four are what makes the two above mean something: hit-testing the
        // poster set gives the exact opposite answers, so pointing the call site back at `frame.faces` cannot
        // pass this file by coincidence.
        XCTAssertNil(StripPlateTapTarget.detectedFace(atImagePoint: Self.movedPoint,
                                                      among: poster, showMarkers: true),
                     "the poster set is why the tap missed the visible marker and fell to play/pause")
        XCTAssertNotNil(StripPlateTapTarget.detectedFace(atImagePoint: Self.posterPoint,
                                                        among: poster, showMarkers: true),
                        "and why it only ever matched where the subject started")
        XCTAssertNotEqual(drawn[0].rect, poster[0].rect,
                          "the whole premise: mid-clip these two sets are not the same set")
        XCTAssertFalse(drawn[0].rect.intersects(poster[0].rect),
                       "the boxes must not overlap or the assertions above prove nothing")
    }

    /// The SCORE CAPTION band travels with the drawn box too — it is drawn by `StripMarkerLayer` offset under
    /// the box it belongs to, so measuring it against the poster rect puts the target where the face used to be.
    func test_scoreCaptionBand_followsTheDrawnBox() {
        // A RECOGNISED track, not an editorially-revealed one: `faces(onFrame:)` computes
        // `identified = kept && !editorial && verdict == .keep`, so an editorial reveal deliberately carries NO
        // name and NO score (showing someone on video asserts no identity) and would never be captioned.
        let trackID = UUID()
        let track = VideoTrack(
            id: trackID,
            observations: [
                VideoTrackObservation(frameIndex: 0, rect: CGRect(x: 0, y: 0, width: 40, height: 40),
                                      isMatch: true, similarity: 0.46, personID: nil,
                                      personName: "mary anne", associationAmbiguous: false),
                VideoTrackObservation(frameIndex: 10, rect: CGRect(x: 100, y: 60, width: 40, height: 40),
                                      isMatch: true, similarity: 0.46, personID: nil,
                                      personName: "mary anne", associationAmbiguous: false),
            ],
            personID: nil, personName: "mary anne", verdict: .keep)
        let timeline = VideoTrackTimeline(tracks: [track])
        let poster = [face(id: trackID, rect: CGRect(x: 0, y: 0, width: 40, height: 40),
                           isMatch: true, isHidden: false, name: "mary anne", similarity: 0.46)]
        let drawn = StripTrackMarkers.faces(posterFaces: poster, timeline: timeline,
                                            surface: surface(at: 2), posterPixelSize: Self.posterSize,
                                            smoother: nil)
        XCTAssertEqual(drawn.count, 1)

        // Picture == poster extent here, so picture space and image space coincide and the band is directly
        // comparable between the two sets.
        let drawnBand = StripScoreCaptionBand.band(forFace: drawn[0].rect, imageSize: Self.posterSize,
                                                   picture: Self.posterSize)
        let posterBand = StripScoreCaptionBand.band(forFace: poster[0].rect, imageSize: Self.posterSize,
                                                    picture: Self.posterSize)
        XCTAssertFalse(drawnBand.intersects(posterBand),
                       "sanity: the two caption bands are in different places, so the check below is real")

        // The drawn face must be captioned at all for this test to mean anything.
        XCTAssertTrue(drawn[0].isMatch && !(drawn[0].name ?? "").isEmpty && drawn[0].similarity != nil,
                      "sanity: only a matched, named, scored face carries a caption")

        XCTAssertEqual(StripPlateTapTarget.scoredFace(atPicturePoint: CGPoint(x: drawnBand.midX,
                                                                             y: drawnBand.midY),
                                                      among: drawn, imageSize: Self.posterSize,
                                                      picture: Self.posterSize, showMarkers: true)?.id,
                       trackID)
        XCTAssertNil(StripPlateTapTarget.scoredFace(atPicturePoint: CGPoint(x: posterBand.midX,
                                                                           y: posterBand.midY),
                                                    among: drawn, imageSize: Self.posterSize,
                                                    picture: Self.posterSize, showMarkers: true),
                     "the caption is not where the poster says it is once the movie has moved")
    }

    // MARK: - a still is byte-identical to what it did before

    /// THE NO-REGRESSION HALF. With no driving surface — every still, every idle Live plate, every off-centre
    /// neighbour — `StripTrackMarkers.faces` returns the poster set verbatim, so the drawn set IS `frame.faces`
    /// and this change moves nothing at all on a photo.
    func test_onAStill_theDrawnSetIsThePosterSet_soNothingMoves() {
        let poster = [face(id: UUID(), rect: CGRect(x: 10, y: 10, width: 30, height: 30))]
        let drawn = StripTrackMarkers.faces(posterFaces: poster, timeline: nil, surface: nil,
                                            posterPixelSize: Self.posterSize,
                                            smoother: nil)
        XCTAssertEqual(drawn, poster)
        XCTAssertEqual(StripPlateTapTarget.detectedFace(atImagePoint: CGPoint(x: 20, y: 20),
                                                        among: drawn, showMarkers: true)?.id,
                       poster[0].id)
    }

    // MARK: - the branch law both halves consult

    /// A movie only drives the plate when all three terms hold. Any one of them false and the picture is the
    /// static poster — which is what `plateFaces` turns into a nil surface, and therefore into `frame.faces`.
    func test_isMovieDriven_requiresAllThreeTerms() {
        XCTAssertTrue(StripPlateTapTarget.isMovieDriven(showsStripVideo: true, motionPlaybackAllowed: true,
                                                        hasPlayer: true))
        XCTAssertFalse(StripPlateTapTarget.isMovieDriven(showsStripVideo: false, motionPlaybackAllowed: true,
                                                         hasPlayer: true))
        XCTAssertFalse(StripPlateTapTarget.isMovieDriven(showsStripVideo: true, motionPlaybackAllowed: false,
                                                         hasPlayer: true))
        XCTAssertFalse(StripPlateTapTarget.isMovieDriven(showsStripVideo: true, motionPlaybackAllowed: true,
                                                         hasPlayer: false))
    }

    // MARK: - markers off, and erased faces

    /// X44 — a HIDDEN marker is a NON-INTERACTIVE one, on both searches.
    func test_markersOff_bothSearchesRefuse() {
        let id = UUID()
        let faces = [face(id: id, rect: CGRect(x: 0, y: 0, width: 40, height: 40),
                          isMatch: true, isHidden: false, name: "mary anne", similarity: 0.46)]
        XCTAssertNil(StripPlateTapTarget.detectedFace(atImagePoint: CGPoint(x: 20, y: 20),
                                                      among: faces, showMarkers: false))
        let band = StripScoreCaptionBand.band(forFace: faces[0].rect, imageSize: Self.posterSize,
                                              picture: Self.posterSize)
        XCTAssertNil(StripPlateTapTarget.scoredFace(atPicturePoint: CGPoint(x: band.midX, y: band.midY),
                                                    among: faces, imageSize: Self.posterSize,
                                                    picture: Self.posterSize, showMarkers: false))
        // Sanity: with markers ON the same taps DO hit, so the assertions above are about the gate.
        XCTAssertNotNil(StripPlateTapTarget.detectedFace(atImagePoint: CGPoint(x: 20, y: 20),
                                                         among: faces, showMarkers: true))
        XCTAssertNotNil(StripPlateTapTarget.scoredFace(atPicturePoint: CGPoint(x: band.midX, y: band.midY),
                                                       among: faces, imageSize: Self.posterSize,
                                                       picture: Self.posterSize, showMarkers: true))
    }

    /// An ERASED face's rect still marks the inpainted hole, but it must not offer "Who is this?" (build 1616).
    /// A MANUAL mask is not a person to name either.
    func test_erasedAndManualFaces_areNotIdentityTargets() {
        let erased = face(id: UUID(), rect: CGRect(x: 0, y: 0, width: 40, height: 40), isRemoved: true)
        let manual = face(id: UUID(), rect: CGRect(x: 0, y: 0, width: 40, height: 40), source: "manual")
        XCTAssertNil(StripPlateTapTarget.detectedFace(atImagePoint: CGPoint(x: 20, y: 20),
                                                      among: [erased], showMarkers: true))
        XCTAssertNil(StripPlateTapTarget.detectedFace(atImagePoint: CGPoint(x: 20, y: 20),
                                                      among: [manual], showMarkers: true))
    }

    // MARK: - which copy the MENU is worded from

    /// THE MENU READS THE POSTER ENTRY, resolved by id. The drawn box is where you POINTED; the whole-track
    /// decision is what the dialog is ABOUT, and only the poster entry carries it frame-independently.
    func test_menuState_resolvesTheDrawnHitBackToThePosterEntry() {
        let id = UUID()
        // The drawn track projection says HIDDEN on this frame; the poster entry — the whole-track answer —
        // says the person is showing. This is the `associationAmbiguous` case in miniature.
        let drawnHit = face(id: id, rect: CGRect(x: 100, y: 60, width: 40, height: 40), isHidden: true)
        let poster = [face(id: id, rect: CGRect(x: 0, y: 0, width: 40, height: 40),
                           isMatch: true, isHidden: false, name: "mary anne")]

        let resolved = StripFaceMenuState.resolve(hit: drawnHit, posterFaces: poster)
        XCTAssertEqual(resolved.isHidden, false,
                       "the dialog must not offer to show someone who is already showing")
        XCTAssertEqual(resolved.name, "mary anne")
        XCTAssertEqual(resolved.rect, CGRect(x: 0, y: 0, width: 40, height: 40),
                       "the poster rect travels with the poster state — the still path matches on it")
        XCTAssertEqual(resolved.id, id)
    }

    /// A track first observed MID-CLIP was never on the poster. It still opens its menu — the clip's reveal acts
    /// on the timeline by track id. WITHOUT a timeline in hand (this call omits it) the hit is the only record
    /// there is, so it falls back to the hit exactly as before; WITH one, the seam mints the whole-track answer
    /// instead — that half is pinned in `StripFaceMenuOnClipsTests` (G1/A96), fixtures and all.
    func test_menuState_fallsBackToTheHit_whenTheTrackIsNotOnThePoster() {
        let hit = face(id: UUID(), rect: CGRect(x: 100, y: 60, width: 40, height: 40))
        XCTAssertEqual(StripFaceMenuState.resolve(hit: hit, posterFaces: []).id, hit.id)
    }

    /// TWO nil ids are TWO UNRELATED FACES, never the same one. A legacy sidecar predates `FaceRecord.id`, so
    /// matching nil to nil would word one face's menu from another's state.
    func test_menuState_neverMatchesNilIdToNilId() {
        let hit = face(id: nil, rect: CGRect(x: 100, y: 60, width: 40, height: 40), isHidden: true)
        let unrelated = [face(id: nil, rect: CGRect(x: 0, y: 0, width: 40, height: 40), isHidden: false)]
        let resolved = StripFaceMenuState.resolve(hit: hit, posterFaces: unrelated)
        XCTAssertEqual(resolved.rect, hit.rect)
        XCTAssertTrue(resolved.isHidden, "a nil id must resolve to itself, not to the first other nil id")
    }

    /// An ERASED poster entry never describes a menu. Unreachable today (removal is stills-only, and on a still
    /// the two sets are the same values) — pinned because a dialog about an inpainted hole is worth refusing
    /// before it can happen rather than after.
    func test_menuState_refusesAnErasedPosterEntry() {
        let id = UUID()
        let hit = face(id: id, rect: CGRect(x: 100, y: 60, width: 40, height: 40))
        let poster = [face(id: id, rect: CGRect(x: 0, y: 0, width: 40, height: 40), isRemoved: true)]
        XCTAssertEqual(StripFaceMenuState.resolve(hit: hit, posterFaces: poster).rect, hit.rect)
    }

    // MARK: - THE WIRING, pinned structurally (the half a unit test could not otherwise reach)

    /// A guard that cannot reach its subject fails loud. No silent fallback, no skip.
    private struct WiringGuardFailure: Error, CustomStringConvertible {
        let description: String
    }

    /// `<repo>/ios/MyClick/Review/LightTable/LightTableView.swift`, from this file's own compile-time path.
    private func lightTableViewSource() throws -> String {
        let iosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // .../ios/MyClickTests/LightTable
            .deletingLastPathComponent()      // .../ios/MyClickTests
            .deletingLastPathComponent()      // .../ios
        let source = iosRoot
            .appendingPathComponent("MyClick").appendingPathComponent("Review")
            .appendingPathComponent("LightTable").appendingPathComponent("LightTableView.swift")
        let text = try XCTUnwrap(
            try? String(contentsOf: source, encoding: .utf8),
            "could not read \(source.path) — this guard asserts on the source text, so a missing source is a "
            + "failure, not a skip")
        XCTAssertFalse(text.isEmpty, "LightTableView.swift read as empty")
        return text
    }

    /// The body of the declaration whose line contains `marker`, from its opening `{` to the matching `}`.
    /// Brace-balanced rather than line-counted, so the guard does not drift as the method grows.
    private func body(containing marker: String, in source: String) throws -> String {
        let start = try XCTUnwrap(source.range(of: marker),
                                  "`\(marker)` is gone from LightTableView.swift — the guard has lost its subject")
        let openBrace = try XCTUnwrap(source.range(of: "{", range: start.lowerBound..<source.endIndex),
                                      "no opening brace after \(marker)")
        var depth = 0
        var index = openBrace.lowerBound
        while index < source.endIndex {
            if source[index] == "{" { depth += 1 }
            if source[index] == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[source.index(after: openBrace.lowerBound)..<index])
                }
            }
            index = source.index(after: index)
        }
        throw WiringGuardFailure(description: "unbalanced braces after \(marker)")
    }

    /// Drop `//` comments so the guard asserts on CODE, not on prose. Both bodies under test carry long notes
    /// that name the very symbol being asserted absent, and a guard that cannot tell an explanation from a call
    /// is a guard that fails for the wrong reason.
    private func codeOnly(_ body: String) -> String {
        body.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                guard let comment = line.range(of: "//") else { return String(line) }
                return String(line[line.startIndex..<comment.lowerBound])
            }
            .joined(separator: "\n")
    }

    /// THE GUARD THE WHOLE FILE IS FOR. `frameView`'s single-tap handler must resolve its faces through
    /// `plateFaces` and must not reach for `frame.faces` on its own — that revert is A36, and it is invisible to
    /// every behavioural test above because the SwiftUI body cannot be invoked from here.
    ///
    /// The old hit-test SPELLINGS are asserted absent, not the bare identifier: `frame.faces` legitimately
    /// appears in this body exactly once, as the `posterFaces:` argument that words the menu, and a guard that
    /// banned it outright would have to be deleted the first time someone read the poster set for a good reason.
    /// So the two dangerous shapes are named — the `first(where:)` search that WAS the defect, and the poster
    /// set handed to the seam as the set to search — and the legitimate read is pinned positively beside them.
    func test_theTapHandler_hitTestsPlateFaces_andNeverThePosterSet() throws {
        let source = try lightTableViewSource()
        let code = codeOnly(try body(containing: ".onTapGesture(count: 1, coordinateSpace: .local)", in: source))

        XCTAssertTrue(code.contains("placeManualMask"),
                      "sanity: the extracted body is not the strip's single-tap handler")
        XCTAssertTrue(code.contains("plateFaces(for: frame, at: index)"),
                      "A36: the tap must resolve its faces through `plateFaces` — the set the plate drew")
        XCTAssertTrue(code.contains("StripPlateTapTarget.detectedFace"),
                      "A36: the identity hit-test must go through the seam this file pins")
        XCTAssertTrue(code.contains("StripPlateTapTarget.scoredFace"),
                      "A36: the score-caption hit-test must go through the seam too — it was the second half")
        XCTAssertTrue(code.contains("among: drawnFaces"),
                      "A36: and both must be handed the DRAWN set")
        XCTAssertFalse(code.contains("frame.faces.first"),
                       "A36: this is the exact search that shipped in July and cost the strip its face menu on "
                       + "every moving clip — the plate had already been repointed at the tracking set, and "
                       + "this line kept reading the static poster boxes the subject had walked out of")
        XCTAssertFalse(code.contains("among: frame.faces"),
                       "A36: the seam must never be handed the poster set as the set to search — that is the "
                       + "same defect wearing the fix's clothes")
        XCTAssertTrue(code.contains("posterFaces: frame.faces"),
                      "A36: the menu is WORDED from the poster entry (whole-track, frame-independent) even "
                      + "though the tap is RESOLVED against the drawn box. See `StripFaceMenuState`.")
        XCTAssertTrue(code.contains("StripFaceMenuState.resolve"),
                      "A36: ...and by id, through the seam")
        XCTAssertTrue(code.contains("stripVideoSurface.pause()"),
                      "A36: pause before presenting the menu — what you see must be what you act on")
    }

    /// The other half of the same law: every picture branch on the plate draws `plateFaces`. If one of them
    /// drifts back to `frame.faces`, the drawn set and the tapped set are two sets again — the same failure
    /// mode, arriving from the other side.
    func test_thePlate_drawsPlateFaces_onEveryPictureBranch() throws {
        let source = try lightTableViewSource()
        let code = codeOnly(try body(containing: "private func plate(_ frame: LightTableFrame, at index: Int)",
                                     in: source))

        XCTAssertTrue(code.contains("NegativeTrimFrame"),
                      "sanity: the extracted body is not `plate`")
        XCTAssertTrue(code.contains("let drawnFaces = plateFaces(for: frame, at: index)"),
                      "A36: the plate resolves its face set ONCE, through the same call the tap uses")
        XCTAssertFalse(code.contains("faces: frame.faces"),
                       "A36: no picture branch may draw the static poster set directly — it must draw "
                       + "`drawnFaces`, so the marker you see is the marker you can touch")
        XCTAssertFalse(code.contains("stripFaces(for: frame"),
                       "A36: `plate` must not choose a face set of its own; `plateFaces` owns that branch and "
                       + "the tap handler consults the same one")
    }
}
