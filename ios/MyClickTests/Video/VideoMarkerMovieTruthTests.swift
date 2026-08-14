import XCTest
import CoreGraphics
@testable import MyClick

/// THE MOVIE-TRUTH TIME -> FRAME MAPPING (A39) — the fix for "the markers are very delayed, not on the faces".
///
/// THE DEFECT THESE LOCK OUT, device data: during playback the face markers trailed the faces by a lag that
/// GREW LINEARLY through the clip and reset at loop start. `nearestFrameIndex` mapped playback time
/// proportionally using `maxFrameIndex + 1` as the movie's frame count — but that is the last OBSERVED frame,
/// not the movie's last frame, so any clip whose faces vanish before the end (the normal case) compressed the
/// timebase: marker data for time t came from movie time t*F/N. The crossing clip sealed F=305 observed frames
/// against ~385 real frames — markers ~2.1 s behind by clip end — while clip f7348afc (315/315) did not trail.
///
/// TWO TRUTH SOURCES, ONE LAW. New clips SEAL the truth (Pass 1's decoded frame count + measured fps —
/// `sealedFrameCount` / `sealedFrameRate`); legacy clips map by the MEASURED truth the playing surface reads
/// off its own video track (`VideoTrackTimeline.MovieTiming`), no reseal needed. The old proportional form
/// survives only as the documented fallback when neither truth exists. Both marker surfaces — the strip
/// (`StripTrackMarkers.faces`) and the loupe (`displayFaces`) — consume the one law; the structural guards at
/// the bottom pin their call sites the same way `StripPlateTapTargetTests` pins the tap wiring. The chain's
/// first link — the controller MEASURING the truth off the video track rather than the asset — is pinned
/// BEHAVIOURALLY in `EmbeddedRenderMovieControllerTests` (the audio-tail fixture), not structurally: that
/// site is reachable with a real asset, and a behavioural pin catches any spelling of the revert.
@MainActor
final class VideoMarkerMovieTruthTests: XCTestCase {

    // MARK: - fixtures

    private func obs(frame: Int, rect: CGRect? = nil) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame,
                              rect: rect ?? CGRect(x: 10, y: 10, width: 20, height: 20),
                              isMatch: false, similarity: 0,
                              personID: nil, personName: nil, associationAmbiguous: false)
    }

    /// THE DEVICE SHAPE: a track observed on frames 0...304 (F=305) of a 385-frame movie at 30 fps — the
    /// faces leave the shot ~2.7 s before the clip ends, which is the ordinary case, not the edge case.
    /// Each observation's rect encodes its own frame index (x == frame), so a resolved marker rect states
    /// on its face WHICH frame the mapping selected.
    private func compressedTimeline() -> VideoTrackTimeline {
        let track = VideoTrack(
            id: UUID(),
            observations: (0..<305).map { obs(frame: $0, rect: CGRect(x: CGFloat($0), y: 0,
                                                                      width: 10, height: 10)) },
            personID: nil, personName: nil, verdict: .obscure)
        return VideoTrackTimeline(tracks: [track])
    }

    /// The 385-frame movie's truth: 30 fps, video track 385/30 s long.
    private let movieTruth = VideoTrackTimeline.MovieTiming(videoDurationSeconds: 385.0 / 30.0,
                                                            frameCount: 385)

    // MARK: - the compressed-timeline shape (the headline)

    /// THE HEADLINE ASSERTION, in the device's own numbers. At t=10 s of a 30 fps movie the frame on screen
    /// is round(10 x 30) = 300. The old mapping selected ~0.79 of that — frame 237, marker data from 2.1 s
    /// ago — and that spelling is asserted as WRONG right beside the fix, so pointing the law back at
    /// `maxFrameIndex + 1` cannot pass this file.
    func test_compressedTimeline_mapsAgainstTheMovie_notAgainstObservedFrames() {
        let timeline = compressedTimeline()
        let corrected = timeline.nearestFrameIndex(timeSeconds: 10,
                                                   durationSeconds: movieTruth.videoDurationSeconds,
                                                   movie: movieTruth)
        XCTAssertNotNil(corrected)
        XCTAssertLessThanOrEqual(abs(corrected! - 300), 1,
                                 "t=10s of a 30fps movie is frame 300 — got \(corrected!)")

        // THE OLD MAPPING, ASSERTED AS WRONG. Without a movie truth the law falls back to the proportional
        // form, and this is exactly the compression the device measured: 10/12.83 x 305 = frame 237.
        let old = timeline.nearestFrameIndex(timeSeconds: 10,
                                             durationSeconds: movieTruth.videoDurationSeconds,
                                             movie: nil)
        XCTAssertEqual(old, 237,
                       "the documented fallback is the old compression — if this moved, the fallback changed")
        XCTAssertNotEqual(old, corrected,
                          "the whole defect: proportional-over-observed and movie-truth genuinely disagree here")
    }

    /// An UNCOMPRESSED clip (faces observed to the last frame, like device clip f7348afc at 315/315) maps
    /// the same under both arms — the fix moves nothing on the clips that were never wrong.
    func test_uncompressedTimeline_isUnchangedByTheMovieTruth() {
        let track = VideoTrack(
            id: UUID(),
            observations: (0..<315).map { obs(frame: $0) },
            personID: nil, personName: nil, verdict: .obscure)
        let timeline = VideoTrackTimeline(tracks: [track])
        let truth = VideoTrackTimeline.MovieTiming(videoDurationSeconds: 315.0 / 30.0, frameCount: 315)
        for t in stride(from: 0.0, through: 10.5, by: 0.5) {
            XCTAssertEqual(
                timeline.nearestFrameIndex(timeSeconds: t, durationSeconds: truth.videoDurationSeconds,
                                           movie: truth),
                timeline.nearestFrameIndex(timeSeconds: t, durationSeconds: truth.videoDurationSeconds,
                                           movie: nil),
                "at t=\(t): a 315/315 clip must map identically with and without the movie truth")
        }
    }

    // MARK: - the audio tail (T2)

    /// Pass 2 flushes the whole audio tail after the last video frame, so on a mic-on clip the ASSET
    /// commonly outlives the VIDEO. The mapping keys off the video track's 12.0 s, never the asset's 12.9 —
    /// keyed off the asset, every index undershoots (t=6 s would read frame 167 instead of 180).
    func test_audioTail_mappingKeysOffTheVideoTrack_notTheAsset() {
        let track = VideoTrack(
            id: UUID(),
            observations: (0..<360).map { obs(frame: $0) },
            personID: nil, personName: nil, verdict: .obscure)
        let timeline = VideoTrackTimeline(tracks: [track])
        // The controller derives the measured truth FROM THE VIDEO TRACK by construction.
        let truth = VideoTrackTimeline.MovieTiming(videoTrackDurationSeconds: 12.0, nominalFrameRate: 30)
        XCTAssertEqual(truth?.videoDurationSeconds, 12.0)
        XCTAssertEqual(truth?.frameCount, 360)

        // Even handed the ASSET duration as the fallback denominator, the truth arm keys off 12.0.
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 6, durationSeconds: 12.9, movie: truth), 180)
        // The under-shoot this outlaws, pinned beside it: the asset-keyed proportional answer.
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 6, durationSeconds: 12.9, movie: nil), 167)
        // A playhead in the audio tail (past the video's end) holds the LAST video frame, matching the
        // frozen picture — it must not walk past the movie.
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 12.7, durationSeconds: 12.9, movie: truth),
                       359)
    }

    // MARK: - the sealed truth (Part B) and the legacy sidecar

    /// A timeline sealed WITH the movie truth maps EXACTLY off its own fields — outranking whatever the
    /// caller measured (a deliberately wrong estimate here) and the fallback denominator both.
    func test_sealedTruth_outranksTheCallerEstimate() {
        var timeline = compressedTimeline()
        timeline.sealedFrameCount = 385
        timeline.sealedFrameRate = 30
        let wrongEstimate = VideoTrackTimeline.MovieTiming(videoDurationSeconds: 99, frameCount: 42)
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 10, durationSeconds: 99,
                                                  movie: wrongEstimate), 300)
        // And clamps to ITS OWN last frame, not the estimate's.
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 1000, durationSeconds: 99,
                                                  movie: wrongEstimate), 384)
    }

    /// THE FORMAT RULE. `VideoTrackTimeline` is persisted and `PocketJournal`'s decode is FAIL-LOUD, so the
    /// new fields must be invisible to a legacy decoder and absent-tolerated by the new one. Encoding a
    /// truth-less timeline produces a sidecar WITHOUT the keys (byte-shape a legacy build also wrote); that
    /// decodes to nil fields and maps via the measured movie truth. A sealed one round-trips exactly.
    func test_sidecarFormat_legacyDecodes_sealedRoundTrips() throws {
        // A timeline sealed BEFORE the fields existed: encode with defaults — the keys must be ABSENT,
        // not null, so an old decoder's synthesized Codable is equally untroubled by it.
        let legacy = compressedTimeline()
        let legacyData = try JSONEncoder().encode(legacy)
        let legacyJSON = String(decoding: legacyData, as: UTF8.self)
        XCTAssertFalse(legacyJSON.contains("sealedFrameCount"),
                       "a nil movie truth must be omitted from the sidecar, not written as null")
        XCTAssertFalse(legacyJSON.contains("sealedFrameRate"))

        let decodedLegacy = try JSONDecoder().decode(VideoTrackTimeline.self, from: legacyData)
        XCTAssertNil(decodedLegacy.sealedFrameCount)
        XCTAssertNil(decodedLegacy.sealedFrameRate)
        // ...and such a clip maps via the measured movie truth — Part A, no reseal needed.
        XCTAssertEqual(decodedLegacy.nearestFrameIndex(timeSeconds: 10,
                                                       durationSeconds: movieTruth.videoDurationSeconds,
                                                       movie: movieTruth), 300)

        // A sealed timeline keeps its truth across the sidecar round trip and maps exactly off it.
        var sealed = compressedTimeline()
        sealed.sealedFrameCount = 385
        sealed.sealedFrameRate = 30
        let decodedSealed = try JSONDecoder().decode(VideoTrackTimeline.self,
                                                     from: JSONEncoder().encode(sealed))
        XCTAssertEqual(decodedSealed.sealedFrameCount, 385)
        XCTAssertEqual(decodedSealed.sealedFrameRate, 30)
        XCTAssertEqual(decodedSealed.nearestFrameIndex(timeSeconds: 10, durationSeconds: 1, movie: nil),
                       300, "the sealed truth needs nothing from the caller")
    }

    // MARK: - loop restart

    /// The lag RESET AT LOOP START on device because the compression is proportional to t. The law itself
    /// must wrap honestly: t back at 0 is frame 0 on every arm.
    func test_loopRestart_wrapsToFrameZero_onEveryArm() {
        var sealed = compressedTimeline()
        sealed.sealedFrameCount = 385
        sealed.sealedFrameRate = 30
        XCTAssertEqual(sealed.nearestFrameIndex(timeSeconds: 0, durationSeconds: 12.9, movie: movieTruth), 0)
        let legacy = compressedTimeline()
        XCTAssertEqual(legacy.nearestFrameIndex(timeSeconds: 0, durationSeconds: 12.9, movie: movieTruth), 0)
        XCTAssertEqual(legacy.nearestFrameIndex(timeSeconds: 0, durationSeconds: 12.9, movie: nil), 0)
    }

    // MARK: - the measured truth's own guards

    /// A degenerate or still-loading track offers NO truth — the derivation refuses rather than let the
    /// mapping divide by a placeholder (the same posture as the surfaces' zero-extent guard).
    func test_movieTiming_refusesDegenerateInputs() {
        XCTAssertNil(VideoTrackTimeline.MovieTiming(videoTrackDurationSeconds: 0, nominalFrameRate: 30))
        XCTAssertNil(VideoTrackTimeline.MovieTiming(videoTrackDurationSeconds: -1, nominalFrameRate: 30))
        XCTAssertNil(VideoTrackTimeline.MovieTiming(videoTrackDurationSeconds: .nan, nominalFrameRate: 30))
        XCTAssertNil(VideoTrackTimeline.MovieTiming(videoTrackDurationSeconds: .infinity,
                                                    nominalFrameRate: 30))
        XCTAssertNil(VideoTrackTimeline.MovieTiming(videoTrackDurationSeconds: 12, nominalFrameRate: 0))
        XCTAssertNil(VideoTrackTimeline.MovieTiming(videoTrackDurationSeconds: 12, nominalFrameRate: -30))
        XCTAssertNil(VideoTrackTimeline.MovieTiming(videoTrackDurationSeconds: 12,
                                                    nominalFrameRate: .nan))
    }

    // MARK: - both surfaces consume the one law

    /// THE STRIP, behaviourally: handed the measured movie truth, the resolver draws the marker for the
    /// frame the movie is SHOWING (300), not the frame the compression selected (237). The rects encode
    /// their frame index, so the assertion reads the selected frame straight off the marker.
    func test_stripResolver_consumesTheMovieTruth() {
        let timeline = compressedTimeline()
        let size = CGSize(width: 385, height: 385)   // poster == movie extent: isolate time from geometry
        let native = CGSize(width: 385, height: 385)
        let drawn = StripTrackMarkers.faces(
            posterFaces: [],
            timeline: timeline,
            surface: StripTrackMarkers.Surface(nativeVideoSize: native, preferredTransform: .identity,
                                               currentSeconds: 10,
                                               durationSeconds: movieTruth.videoDurationSeconds,
                                               movieTiming: movieTruth),
            posterPixelSize: size,
            smoother: nil)
        XCTAssertEqual(drawn.count, 1)
        XCTAssertEqual(drawn[0].rect.minX, 300, accuracy: 0.001,
                       "the strip's marker must come from the frame on screen, not from 79% of it")

        // Without the truth the same call selects the compressed frame — the resolver genuinely reads it.
        let compressed = StripTrackMarkers.faces(
            posterFaces: [],
            timeline: timeline,
            surface: StripTrackMarkers.Surface(nativeVideoSize: native, preferredTransform: .identity,
                                               currentSeconds: 10,
                                               durationSeconds: movieTruth.videoDurationSeconds,
                                               movieTiming: nil),
            posterPixelSize: size,
            smoother: nil)
        XCTAssertEqual(compressed[0].rect.minX, 237, accuracy: 0.001)
    }

    // MARK: - THE WIRING, pinned structurally (the half a unit test cannot reach)

    /// A guard that cannot reach its subject fails loud. No silent fallback, no skip.
    private struct WiringGuardFailure: Error, CustomStringConvertible {
        let description: String
    }

    private func source(_ pathComponents: [String]) throws -> String {
        let iosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // .../ios/MyClickTests/Video
            .deletingLastPathComponent()      // .../ios/MyClickTests
            .deletingLastPathComponent()      // .../ios
        let url = pathComponents.reduce(iosRoot) { $0.appendingPathComponent($1) }
        let text = try XCTUnwrap(
            try? String(contentsOf: url, encoding: .utf8),
            "could not read \(url.path) — this guard asserts on the source text, so a missing source is a "
            + "failure, not a skip")
        XCTAssertFalse(text.isEmpty, "\(url.lastPathComponent) read as empty")
        return text
    }

    /// The body of the declaration whose line contains `marker`, from its opening `{` to the matching `}` —
    /// brace-balanced, same instrument as `StripPlateTapTargetTests`.
    private func body(containing marker: String, in source: String, file: String) throws -> String {
        let start = try XCTUnwrap(source.range(of: marker),
                                  "`\(marker)` is gone from \(file) — the guard has lost its subject")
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

    /// Drop `//` comments so the guard asserts on CODE, not on prose.
    private func codeOnly(_ body: String) -> String {
        body.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                guard let comment = line.range(of: "//") else { return String(line) }
                return String(line[line.startIndex..<comment.lowerBound])
            }
            .joined(separator: "\n")
    }

    /// THE LOUPE consumes the same corrected law. `displayFaces` is a private SwiftUI computed property —
    /// unreachable from a unit test — so its mapping call is pinned on the source text: it must hand the
    /// controller's measured truth to `nearestFrameIndex`, and must never pass a bare nil in its place.
    func test_theLoupe_handsTheMovieTruthToTheSharedLaw() throws {
        let text = try source(["MyClick", "Review", "LightTable", "LightTableInspectEditor.swift"])
        let code = codeOnly(try body(containing: "private var displayFaces: [ReviewFace]",
                                     in: text, file: "LightTableInspectEditor.swift"))
        XCTAssertTrue(code.contains("timeline.nearestFrameIndex"),
                      "sanity: the extracted body is the loupe's per-frame projection")
        XCTAssertTrue(code.contains("movie: surface.movieTiming"),
                      "A39: the loupe must map through the controller's measured movie truth")
        XCTAssertFalse(code.contains("movie: nil"),
                       "A39: a hardcoded nil truth is the compressed mapping wearing the fix's signature")
    }

    /// THE STRIP's resolver goes through the same argument — one law, two surfaces, zero drift.
    func test_theStripResolver_handsTheMovieTruthToTheSharedLaw() throws {
        let text = try source(["MyClick", "Review", "LightTable", "LightTableLayout.swift"])
        let code = codeOnly(try body(containing: "static func faces(posterFaces: [FaceRecord]",
                                     in: text, file: "LightTableLayout.swift"))
        XCTAssertTrue(code.contains("timeline.nearestFrameIndex"),
                      "sanity: the extracted body is the strip's resolver")
        XCTAssertTrue(code.contains("movie: surface.movieTiming"),
                      "A39: the strip must map through the surface's measured movie truth")
        XCTAssertFalse(code.contains("movie: nil"),
                       "A39: a hardcoded nil truth is the compressed mapping wearing the fix's signature")
    }

    /// AND THE TRUTH ITSELF IS CARRIED, not re-measured ad hoc: the strip's `Surface` is built from the
    /// controller's `movieTiming` at both construction sites, so the loupe and the strip read the SAME
    /// measurement off the SAME async load.
    func test_theSurfaceConstructions_carryTheControllersTruth() throws {
        let view = try source(["MyClick", "Review", "LightTable", "LightTableView.swift"])
        let stripBody = codeOnly(try body(containing: "private func stripFaces(for frame: LightTableFrame",
                                          in: view, file: "LightTableView.swift"))
        XCTAssertTrue(stripBody.contains("movieTiming: $0.movieTiming"),
                      "A39: the strip's Surface must carry the controller's measured truth")

        let editor = try source(["MyClick", "Review", "LightTable", "LightTableInspectEditor.swift"])
        let syncBody = codeOnly(try body(
            containing: "private func syncLoupeAfterKeyPhotoChange(playheadSeconds: Double)",
            in: editor, file: "LightTableInspectEditor.swift"))
        XCTAssertTrue(syncBody.contains("movieTiming: liveScrubSurface.movieTiming"),
                      "A39: the key-photo rebuild maps through the scrub surface's measured truth")
    }
}
