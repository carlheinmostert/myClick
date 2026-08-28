import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// G10 — the identification floor on the VIDEO path (Pass 1 seals the refusal; render time reads only the
/// sealed flag).
///
/// THE CONTRACT UNDER TEST:
///   1. SEALED AT ANALYSIS TIME (ruling R6) — `VideoTrackAnalyser` copies the engine's `belowSizeFloor`
///      refusal onto the observation it seals (`true` when flagged, `nil` otherwise — the
///      `corroboration` / `editorialReveal` idiom, so legacy sidecars decode and render as before). A
///      floor recalibration must never re-describe an old render, so nothing at render time re-derives
///      the flag from the rect.
///   2. AHEAD OF ALL EVIDENCE ARMS (rulings R2+R3) — in `VideoTrack.shouldObscure` the sealed flag
///      obscures the frame before the verdict, the corroboration floor, and the bridge are consulted: a
///      sub-floor frame carries no identity evidence by construction, so no bridge may carry it and no
///      sealed score may clear it. The editorial reveal stays FIRST — an explicit user reveal asserts no
///      identity, so the floor has nothing to refuse there.
///   3. NOT A FLANKER — a sub-floor observation never renders clear standing alone, so it can neither
///      flank a dip for the bridge nor vouch for an unobserved gap frame beside it.
///   4. TRACK-LEVEL for the menus — `VideoTrack.belowSizeFloor` is true exactly when NO observation of
///      the track was at/above the floor, and `faces(onFrame:)` / `posterFaces` mint that whole-person
///      answer onto their `FaceRecord`s (the menu seam's pins live in `StripFaceMenuSizeFloorTests`).
final class VideoIdentificationFloorTests: XCTestCase {

    private let personA = UUID()

    private func rect(_ i: Int = 0) -> CGRect { CGRect(x: 10 + i, y: 10, width: 20, height: 20) }

    /// A hand-built observation, mirroring `VideoClearCorroborationFloorTests.obs` with the G10 flag added.
    private func obs(_ frame: Int, sim: Double, match: Bool = false, ambiguous: Bool = false,
                     corroboration: Double? = nil, belowSizeFloor: Bool? = nil) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: rect(frame), isMatch: match,
                              similarity: sim, personID: match ? personA : nil,
                              personName: match ? "Carl" : nil, associationAmbiguous: ambiguous,
                              corroboration: corroboration, belowSizeFloor: belowSizeFloor)
    }

    private func keptTrack(_ observations: [VideoTrackObservation]) -> VideoTrack {
        VideoTrack(id: UUID(), observations: observations,
                   personID: personA, personName: "Carl", verdict: .keep)
    }

    private func solid(_ w: Int = 64, _ h: Int = 64) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    private func face(rect: CGRect, match: Bool, sim: Double,
                      belowSizeFloor: Bool = false) -> RecognizedFace {
        RecognizedFace(rect: rect, isMatch: match, personName: match ? "Carl" : nil,
                       similarity: sim, personID: match ? personA : nil,
                       belowSizeFloor: belowSizeFloor)
    }

    // MARK: - Sealing (ruling R6)

    /// Pass 1 seals the engine's refusal per observation: `true` where the engine flagged the frame, `nil`
    /// where it scored — never a re-derivation from the rect (the fixture's boxes are all the same size on
    /// purpose, so only the carried flag can explain the sealed values).
    func test_analyser_sealsTheEngineRefusal_perObservation() {
        let box = rect()
        let frames: [[RecognizedFace]?] = [
            [face(rect: box, match: false, sim: 0, belowSizeFloor: true)],
            [face(rect: box, match: false, sim: 0.4)],
        ]
        var analyser = VideoTrackAnalyser(recognizer: FloorScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<2 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(timeline.tracks[0].observations.map(\.belowSizeFloor), [true, nil],
                       "true where the engine refused, nil where it scored — the sealed record, verbatim")
    }

    /// The sealed flag survives Codable, and a record written BEFORE the flag existed decodes with nil —
    /// the additive-optional contract every timeline field holds to (`PocketJournal` decode is fail-loud,
    /// so a required field here would hard-fail every legacy clip).
    func test_flag_roundTripsCodable_andLegacyRecordsDecodeNil() throws {
        let track = keptTrack([obs(0, sim: 0, belowSizeFloor: true), obs(1, sim: 0.5, match: true)])
        let timeline = VideoTrackTimeline(tracks: [track])
        let decoded = try JSONDecoder().decode(VideoTrackTimeline.self,
                                               from: JSONEncoder().encode(timeline))
        XCTAssertEqual(decoded, timeline)
        XCTAssertEqual(decoded.tracks[0].observations.map(\.belowSizeFloor), [true, nil])

        // Legacy shape: strip the key and re-decode — nil, and the render reads it as "not flagged".
        var json = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(timeline)) as! [String: Any]
        var tracks = json["tracks"] as! [[String: Any]]
        var observations = tracks[0]["observations"] as! [[String: Any]]
        for i in observations.indices { observations[i].removeValue(forKey: "belowSizeFloor") }
        tracks[0]["observations"] = observations
        json["tracks"] = tracks
        let legacy = try JSONDecoder().decode(VideoTrackTimeline.self,
                                              from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(legacy.tracks[0].observations.map(\.belowSizeFloor), [nil, nil],
                       "a sidecar sealed before the flag existed must decode cleanly, unflagged")
    }

    // MARK: - Render-time application (rulings R2 + R3)

    /// **THE BRIDGE CANNOT CARRY A SUB-FLOOR FRAME.** The flagged observation sits ONE frame from genuine
    /// evidence on each side — exactly the dip the A87 bridge exists to ride through — and even carries a
    /// (hand-built) floor-clearing similarity and corroboration of its own. It blurs regardless: the floor
    /// term runs ahead of every evidence arm.
    func test_subFloorObservation_blursEvenWhenFlankedByEvidenceWithinTwoFrames() {
        let track = keptTrack([obs(0, sim: 0.5, match: true, corroboration: 0.5),
                               obs(1, sim: 0.6, match: true, corroboration: 0.6, belowSizeFloor: true),
                               obs(2, sim: 0.5, match: true, corroboration: 0.5)])
        XCTAssertTrue(track.shouldObscure(onFrame: 1),
                      "a frame Pass 1 refused to score has no evidence for anything to clear — not the "
                      + "verdict, not its own sealed scores, and not the bridge")
        XCTAssertFalse(track.shouldObscure(onFrame: 0), "the genuine flankers themselves stay clear")
        XCTAssertFalse(track.shouldObscure(onFrame: 2))
    }

    /// **THE EDITORIAL REVEAL STILL CLEARS A SUB-FLOOR FRAME** (ruling R3): show-anyway is the user's
    /// explicit whole-track call and asserts no identity, so there is nothing for the floor to refuse.
    /// Association ambiguity still blurs under a reveal, exactly as before.
    func test_editorialReveal_stillClearsASubFloorFrame() {
        let stranger = VideoTrack(id: UUID(),
                                  observations: [obs(0, sim: 0, belowSizeFloor: true),
                                                 obs(1, sim: 0, ambiguous: true, belowSizeFloor: true)],
                                  personID: nil, personName: nil, verdict: .obscure)
        let revealed = VideoTrackTimeline(tracks: [stranger]).applyingEditorialReveal(trackID: stranger.id)
        XCTAssertTrue(revealed.blurBoxes(onFrame: 0).isEmpty,
                      "an explicit user reveal is not gated by the floor")
        XCTAssertEqual(revealed.blurBoxes(onFrame: 1), [rect(1)],
                       "ambiguity still blurs under a reveal — the floor changed nothing there")
    }

    /// A sub-floor observation is NOT a flanker: the dip beside it stays covered (no bridge), and an
    /// unobserved gap frame it neighbours holds obscured (a gap is cleared only by neighbours that render
    /// clear on their OWN evidence, which a refused frame never does).
    func test_subFloorObservation_cannotFlankABridge_orClearAGap() {
        let bridge = keptTrack([obs(0, sim: 0.6, match: true, corroboration: 0.6, belowSizeFloor: true),
                                obs(1, sim: 0.1, corroboration: 0.1),
                                obs(2, sim: 0.6, match: true, corroboration: 0.6)])
        XCTAssertTrue(bridge.shouldObscure(onFrame: 1),
                      "no bridge across a dip whose left flanker was refused by the floor")

        let gap = keptTrack([obs(0, sim: 0.6, match: true, corroboration: 0.6),
                             obs(2, sim: 0.6, match: true, corroboration: 0.6, belowSizeFloor: true)])
        XCTAssertEqual(gap.obscuringBox(onFrame: 1), rect(0),
                       "a gap flanked by a refused frame holds the previous box obscured — fail closed")
    }

    /// The whole-clip fail-closed shape, end to end through the real Pass 1: a track whose every frame the
    /// engine refused stays obscured on every frame — verdict obscure (a refused face can never match, so
    /// nothing promotes), boxes everywhere.
    func test_endToEnd_allSubFloorTrack_staysObscuredEverywhere() {
        let box = rect()
        let frames: [[RecognizedFace]?] = (0..<4).map { _ in
            [face(rect: box, match: false, sim: 0, belowSizeFloor: true)]
        }
        var analyser = VideoTrackAnalyser(recognizer: FloorScriptedRecognizer(frames: frames))
        let img = solid()
        for _ in 0..<4 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(timeline.tracks[0].verdict, .obscure)
        XCTAssertTrue(timeline.tracks[0].belowSizeFloor, "track-level: never once at/above the floor")
        for frame in 0..<4 {
            XCTAssertEqual(timeline.blurBoxes(onFrame: frame), [box])
        }
    }

    // MARK: - The track-level derivation (the menus' whole-person answer)

    /// `VideoTrack.belowSizeFloor` is "no observation at/above the floor": one scoreable observation
    /// anywhere in the span turns it off, and a legacy track (all flags nil) reads false.
    func test_trackLevelFlag_isNoObservationAtOrAboveTheFloor() {
        XCTAssertTrue(keptTrack([obs(0, sim: 0, belowSizeFloor: true),
                                 obs(1, sim: 0, belowSizeFloor: true)]).belowSizeFloor)
        XCTAssertFalse(keptTrack([obs(0, sim: 0, belowSizeFloor: true),
                                  obs(1, sim: 0.5, match: true)]).belowSizeFloor,
                       "one scoreable sighting means the person is not 'too far away' as a whole")
        XCTAssertFalse(keptTrack([obs(0, sim: 0.5, match: true)]).belowSizeFloor,
                       "a legacy / scored track must never read as refused")
    }

    /// `faces(onFrame:)` and `posterFaces` mint the TRACK-LEVEL answer onto their records — not the one
    /// frame's — so the menus worded from a poster entry and from a mid-clip drawn box agree.
    func test_facesOnFrame_mintTheTrackLevelFlag() {
        let refused = VideoTrack(id: UUID(),
                                 observations: [obs(0, sim: 0, belowSizeFloor: true),
                                                obs(1, sim: 0, belowSizeFloor: true)],
                                 personID: nil, personName: nil, verdict: .obscure)
        let scored = keptTrack([obs(0, sim: 0, belowSizeFloor: true), obs(1, sim: 0.5, match: true)])
        let timeline = VideoTrackTimeline(tracks: [refused, scored])
        let size = CGSize(width: 100, height: 100)

        let poster = timeline.posterFaces(nativeSize: size, transform: .identity)
        XCTAssertEqual(poster.first { $0.id == refused.id }?.belowSizeFloor, true)
        XCTAssertNil(poster.first { $0.id == scored.id }?.belowSizeFloor ?? nil,
                     "the scored track's poster entry stays unflagged even though ITS poster-frame "
                     + "observation was refused — the menu asks a whole-person question")
    }
}

/// Local scripted recognizer (each suite carries its own — the others are file-private).
private final class FloorScriptedRecognizer: VideoFrameRecognizing, @unchecked Sendable {
    private let frames: [[RecognizedFace]?]
    private var index = 0
    init(frames: [[RecognizedFace]?]) { self.frames = frames }
    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        defer { index += 1 }
        return index < frames.count ? frames[index] : []
    }
}
