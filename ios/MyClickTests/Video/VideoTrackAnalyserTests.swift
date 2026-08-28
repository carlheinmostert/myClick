import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// Pass-1 decision logic (#665 / PROTOCOL §8.15) — association, ambiguity sealed as raised (A88), the
/// min-match promotion floor (A87), fail-closed. Uses a scripted recognizer so these tests do not depend
/// on Vision / CoreML. Render-time clearance (the corroboration floor and its bridge) is owned by
/// `VideoClearCorroborationFloorTests`.
final class VideoTrackAnalyserTests: XCTestCase {

    private let personA = UUID()
    private let personB = UUID()

    private func solid(_ w: Int = 64, _ h: Int = 64) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    private func face(rect: CGRect, match: Bool, id: UUID? = nil, name: String? = nil,
                      similarity: Double = 0.8) -> RecognizedFace {
        RecognizedFace(rect: rect, isMatch: match, personName: match ? (name ?? "A") : nil,
                       similarity: similarity, personID: match ? id : nil)
    }

    // MARK: - Fail-closed empty / stranger

    func test_emptyRoster_allTracksObscure() {
        let script = ScriptedRecognizer(frames: [
            [face(rect: CGRect(x: 10, y: 10, width: 20, height: 20), match: false)],
            [face(rect: CGRect(x: 11, y: 11, width: 20, height: 20), match: false)],
        ])
        var analyser = VideoTrackAnalyser(recognizer: script)
        let img = solid()
        analyser.ingest(frame: img, roster: [])
        analyser.ingest(frame: img, roster: [])
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(timeline.tracks[0].verdict, .obscure)
        XCTAssertEqual(timeline.blurBoxes(onFrame: 0).count, 1)
        XCTAssertEqual(timeline.blurBoxes(onFrame: 1).count, 1)
    }

    func test_detectorNil_synthesisesWholeFrameObscure() {
        let script = ScriptedRecognizer(frames: [nil])
        var analyser = VideoTrackAnalyser(recognizer: script)
        let img = solid(80, 60)
        analyser.ingest(frame: img, roster: [])
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        XCTAssertEqual(timeline.tracks[0].verdict, .obscure)
        let boxes = timeline.blurBoxes(onFrame: 0)
        XCTAssertEqual(boxes.count, 1)
        XCTAssertEqual(boxes[0], CGRect(x: 0, y: 0, width: 80, height: 60))
    }

    // MARK: - Keep known + IoU continuity

    func test_confidentMatch_keepsWholeTrack_includingEarlyNonMatchFrames() {
        // Frame 0: a non-matching reading at 0.8 — above the corroboration floor; frames 1–2: confident
        // matches on the same geometric track. Verdict = keep, and every frame carries its own evidence,
        // so all three render clear. (A sub-floor early frame would blur — that is A87's whole point, and
        // `VideoClearCorroborationFloorTests` owns those cases.)
        let box0 = CGRect(x: 10, y: 10, width: 20, height: 20)
        let box1 = CGRect(x: 12, y: 11, width: 20, height: 20)
        let box2 = CGRect(x: 14, y: 12, width: 20, height: 20)
        let script = ScriptedRecognizer(frames: [
            [face(rect: box0, match: false)],
            [face(rect: box1, match: true, id: personA, name: "Ada")],
            [face(rect: box2, match: true, id: personA, name: "Ada")],
        ])
        var analyser = VideoTrackAnalyser(recognizer: script)
        let img = solid()
        for _ in 0..<3 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1)
        let track = timeline.tracks[0]
        XCTAssertEqual(track.verdict, .keep)
        XCTAssertEqual(track.personID, personA)
        XCTAssertEqual(track.personName, "Ada")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 0).isEmpty,
                      "frame 0 clears on its own recorded evidence (0.8, above the floor) — nothing lifts it")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 1).isEmpty)
        XCTAssertTrue(timeline.blurBoxes(onFrame: 2).isEmpty)
    }

    func test_twoPeople_separateTracks_keepAndObscure() {
        let known = CGRect(x: 5, y: 5, width: 18, height: 18)
        let stranger = CGRect(x: 40, y: 40, width: 18, height: 18)
        let script = ScriptedRecognizer(frames: [
            [face(rect: known, match: true, id: personA, name: "Ada"),
             face(rect: stranger, match: false)],
            [face(rect: known.offsetBy(dx: 1, dy: 1), match: true, id: personA, name: "Ada"),
             face(rect: stranger.offsetBy(dx: 1, dy: 0), match: false)],
        ])
        var analyser = VideoTrackAnalyser(recognizer: script)
        let img = solid()
        analyser.ingest(frame: img, roster: [])
        analyser.ingest(frame: img, roster: [])
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 2)
        let kept = timeline.tracks.first { $0.verdict == .keep }
        let obscured = timeline.tracks.first { $0.verdict == .obscure }
        XCTAssertNotNil(kept)
        XCTAssertNotNil(obscured)
        XCTAssertEqual(kept?.personID, personA)
        // Frame 0: only the stranger box is blurred.
        let blur0 = timeline.blurBoxes(onFrame: 0)
        XCTAssertEqual(blur0.count, 1)
        XCTAssertEqual(blur0[0].origin.x, stranger.origin.x, accuracy: 0.1)
    }

    // MARK: - Crossing ambiguity is sealed as raised (A88)

    func test_crossingAmbiguity_staysObscured_andSealsAsRecorded() {
        // Two tracks stand close enough (IoU 0.43 between their boxes) that a detection landing exactly
        // between them is near-tied at IoU 0.667 against each → ambiguous. The winner then matches twice
        // (the promotion floor) and is KEPT — but the ambiguous observation is sealed exactly as recorded
        // and its frame stays covered. The pre-A88 backtrack rewrite turned it into a match at the track's
        // best score, which falsified the record the corroboration floor reads.
        let a = CGRect(x: 10, y: 10, width: 20, height: 20)
        let b = CGRect(x: 18, y: 10, width: 20, height: 20)
        let between = CGRect(x: 14, y: 10, width: 20, height: 20)

        let script = ScriptedRecognizer(frames: [
            [face(rect: a, match: false), face(rect: b, match: false)],
            [face(rect: between, match: false)],
            [face(rect: between, match: true, id: personA, name: "Ada")],
            [face(rect: between, match: true, id: personA, name: "Ada")],
        ])
        var analyser = VideoTrackAnalyser(recognizer: script)
        let img = solid()
        for _ in 0..<4 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        let kept = timeline.tracks.filter { $0.verdict == .keep }
        XCTAssertEqual(kept.count, 1, "two late confident matches must produce a keep track")
        let ambiguous = kept.flatMap(\.observations).filter(\.associationAmbiguous)
        XCTAssertEqual(ambiguous.count, 1,
                       "the near-tie must seal an ambiguous observation on the kept track — the flag is "
                       + "append-only truth now, not something finalize erases")
        for track in kept {
            for obs in track.observations where obs.associationAmbiguous {
                XCTAssertFalse(obs.isMatch, "sealed as recorded — never rewritten into a match")
                XCTAssertTrue(track.shouldObscure(onFrame: obs.frameIndex,
                                                  backfill: timeline.continuityBackfill()),
                              "an unresolved crossing frame stays covered whatever the verdict says")
            }
        }
    }

    // MARK: - A67: the track expiry horizon
    //
    // WHY IT EXISTS. `openTracks` was never pruned and IoU runs against `observations.last`, so a track last
    // seen at frame 0 was still a live candidate at frame 900 — a DIFFERENT person standing where the first
    // one stood inherited their track and their whole-clip verdict. It is also what makes the unbounded
    // in-span hold safe: without it, a track observed at frames 0 and 900 would hold a stale box across all
    // 899 frames between them.

    /// A script that shows `faces` on frame 0, nothing for `gap` frames, then `faces` again.
    private func gappedScript(_ faces: [RecognizedFace], gap: Int) -> ScriptedRecognizer {
        ScriptedRecognizer(frames: [faces] + Array(repeating: [], count: gap) + [faces])
    }

    private func runAll(_ script: ScriptedRecognizer, frames: Int) -> VideoTrackTimeline {
        var analyser = VideoTrackAnalyser(recognizer: script)
        let img = solid()
        for _ in 0..<frames { analyser.ingest(frame: img, roster: []) }
        return analyser.finalize()
    }

    /// A DETECTION PAST THE HORIZON STARTS ITS OWN TRACK. Same rect, same everything — the only variable is
    /// how long the detector went without seeing it. The same rect against itself is IoU 1.0, so the horizon
    /// is the ONLY thing that can stop this continuing the old track.
    func test_trackExpiry_aDetectionPastTheHorizon_doesNotContinueTheOldTrack() {
        let horizon = VideoTrackAnalyser.trackExpiryFrames
        let rect = CGRect(x: 10, y: 10, width: 20, height: 20)
        let timeline = runAll(gappedScript([face(rect: rect, match: false)], gap: horizon),
                              frames: horizon + 2)

        XCTAssertEqual(timeline.tracks.count, 2,
                       "a detection \(horizon + 1) frames after the last sighting must start a new track — "
                       + "continuing the old one lets a different person inherit somebody's verdict")
        XCTAssertEqual(timeline.tracks.map { $0.observations.map(\.frameIndex) },
                       [[0], [horizon + 1]],
                       "each track must hold exactly its own sighting, in the order Pass 1 first saw them")
    }

    /// AND THE OTHER SIDE OF THE LINE. One frame inside the horizon and the SAME script continues one track,
    /// which is what stops this pair passing for some reason other than the horizon.
    func test_trackWithinTheHorizon_stillContinuesTheSameTrack() {
        let horizon = VideoTrackAnalyser.trackExpiryFrames
        let rect = CGRect(x: 10, y: 10, width: 20, height: 20)
        let timeline = runAll(gappedScript([face(rect: rect, match: false)], gap: horizon - 1),
                              frames: horizon + 1)

        XCTAssertEqual(timeline.tracks.count, 1,
                       "a gap of exactly the horizon must still continue the track")
        XCTAssertEqual(timeline.tracks[0].observations.map(\.frameIndex), [0, horizon])
        XCTAssertEqual(timeline.missedFrameStats().longestGap, horizon - 1,
                       "and the whole gap is interior, so the hold covers all of it")
    }

    /// **THE PRIVACY CASE, AND THE REASON THE HORIZON IS NOT MERELY TIDY.** A stranger stands somewhere and
    /// leaves. Much later a RECOGNISED person stands in the same place. Without expiry the two are one track;
    /// `finalize` sees a `personID` on it and gives the whole track a `keep` verdict — so the STRANGER's
    /// frames come out clear. Nobody would see it happen and nothing would say it had.
    func test_trackExpiry_aLaterRecognisedFaceDoesNotClearAnEarlierStranger() {
        let horizon = VideoTrackAnalyser.trackExpiryFrames
        let rect = CGRect(x: 10, y: 10, width: 20, height: 20)
        // Two matched sightings after the gap — the A87 promotion floor asks for two before a keep. The
        // second drifts a pixel so it reads closer to the fresh track's own last box than to the expired
        // stranger's (an IDENTICAL rect would tie the two at IoU 1.0 and flag the frame ambiguous — a
        // different rule than the one under test here).
        let script = ScriptedRecognizer(frames:
            [[face(rect: rect, match: false)]]
            + Array(repeating: [], count: horizon)
            + [[face(rect: rect.offsetBy(dx: 1, dy: 1), match: true, id: personA, name: "Ada")],
               [face(rect: rect.offsetBy(dx: 2, dy: 2), match: true, id: personA, name: "Ada")]])
        let timeline = runAll(script, frames: horizon + 3)

        XCTAssertEqual(timeline.tracks.count, 2, "the two sightings must not be one track")
        XCTAssertEqual(timeline.blurBoxes(onFrame: 0), [rect],
                       "the stranger's own frame must stay obscured — a recognition a second and a half later "
                       + "is not evidence about who this was")
        XCTAssertTrue(timeline.blurBoxes(onFrame: horizon + 1).isEmpty,
                      "and the recognised person is still cleared on their own frames")
        XCTAssertTrue(timeline.blurBoxes(onFrame: horizon + 2).isEmpty)
    }

    /// **EXPIRY MUST NOT RE-ROUTE A MATCH ONTO A LIVE STRANGER.** The horizon removes a candidate from the
    /// association list, and removing a candidate does not merely drop one pairing — it re-runs the whole
    /// greedy assignment, so a detection that used to land on the stale track lands on the NEXT-BEST open one
    /// instead. One match promotes an ENTIRE track, so that re-route hands a live stranger's whole span a
    /// `keep` verdict and ships frames CLEAR that were obscured before the horizon existed.
    ///
    /// The geometry is the point. Three 20x20 boxes on one row: the stale one at x=0 (seen only on frame 0),
    /// a stranger stood at x=12 for the whole clip, and a confident match arriving at x=5 on the frame the
    /// stale track ages out. x=5 against x=0 is IoU 0.6; against x=12 it is 0.48 — both over `continueIoU`,
    /// and the stale one wins. x=12 against x=0 is 0.25, under the gate, which is what keeps the stranger a
    /// separate track in the first place.
    func test_trackExpiry_doesNotRerouteAMatchOntoALiveStrangerTrack() {
        let horizon = VideoTrackAnalyser.trackExpiryFrames
        let staleRect = CGRect(x: 0, y: 10, width: 20, height: 20)
        let strangerRect = CGRect(x: 12, y: 10, width: 20, height: 20)
        let matchRect = CGRect(x: 5, y: 10, width: 20, height: 20)

        // Sanity on the geometry, so a failure below is about the analyser and not about the boxes.
        XCTAssertGreaterThan(BoxMerging.iou(matchRect, staleRect), BoxMerging.iou(matchRect, strangerRect))
        XCTAssertGreaterThan(BoxMerging.iou(matchRect, strangerRect), VideoTrackAnalyser.continueIoU)
        XCTAssertLessThan(BoxMerging.iou(strangerRect, staleRect), VideoTrackAnalyser.continueIoU)

        // Two matched frames at the same spot — the A87 promotion floor asks for two before a keep. The
        // second lands at IoU 1.0 on the fresh track the first one minted, far above every rival, so
        // nothing here is ambiguous and the pair reads as one person seen twice.
        let frames: [[RecognizedFace]?] =
            [[face(rect: staleRect, match: false)]]
            + Array(repeating: [face(rect: strangerRect, match: false)], count: horizon)
            + [[face(rect: matchRect, match: true, id: personA, name: "Ada")],
               [face(rect: matchRect, match: true, id: personA, name: "Ada")]]
        let timeline = runAll(ScriptedRecognizer(frames: frames), frames: horizon + 3)

        XCTAssertEqual(timeline.blurBoxes(onFrame: horizon / 2), [strangerRect],
                       "the live stranger must stay obscured — a match that could only reach their track "
                       + "because a BETTER candidate expired is not evidence about who they are")
        XCTAssertEqual(timeline.blurBoxes(onFrame: 0), [staleRect],
                       "and the stale track the match really overlapped must stay obscured too")
        let kept = timeline.tracks.filter { $0.verdict == .keep }
        XCTAssertEqual(kept.map { $0.observations.map(\.frameIndex) }, [[horizon + 1, horizon + 2]],
                       "exactly one track is kept, and it holds only the frames the match was actually seen on")
    }

    /// EXPIRING A TRACK MUST NOT REORDER THE TIMELINE. Track order is the order of `blurBoxes`' array and of
    /// the poster's markers, and the expiry moves tracks onto a second list — so `finalize` has to put them
    /// back in the order Pass 1 first saw them, not open-tracks-last.
    func test_trackExpiry_preservesCreationOrder() {
        let horizon = VideoTrackAnalyser.trackExpiryFrames
        let left = CGRect(x: 5, y: 5, width: 18, height: 18)
        let right = CGRect(x: 40, y: 40, width: 18, height: 18)   // no overlap with `left`
        // The right-hand face is present on EVERY frame, so its track never expires. The left-hand one is seen
        // on frame 0 and again past the horizon, so its first track expires and a third is minted.
        let frames: [[RecognizedFace]?] =
            [[face(rect: left, match: false), face(rect: right, match: false)]]
            + Array(repeating: [face(rect: right, match: false)], count: horizon)
            + [[face(rect: left, match: false), face(rect: right, match: false)]]
        let timeline = runAll(ScriptedRecognizer(frames: frames), frames: horizon + 2)

        XCTAssertEqual(timeline.tracks.count, 3,
                       "left expires and is re-minted; right is seen every frame and stays one track")
        XCTAssertEqual(timeline.tracks.map { $0.observations[0].frameIndex }, [0, 0, horizon + 1],
                       "tracks must come back in creation order — the expired one first, not last")
        XCTAssertEqual(timeline.tracks[0].observations.map(\.frameIndex), [0],
                       "the expired left-hand track kept exactly its one sighting")
        XCTAssertEqual(timeline.tracks[1].observations.count, horizon + 2,
                       "the right-hand track was seen on every frame and must be intact")
    }

    /// THE TUNING SIGNAL. `longestGap` is capped by the horizon by construction now, so the expiry count is
    /// the only number left that says whether the horizon is biting. It has to count the thing it names, in
    /// both directions.
    func test_expiredTrackCount_countsOnlyTracksTheHorizonClosed() {
        let horizon = VideoTrackAnalyser.trackExpiryFrames
        let rect = CGRect(x: 10, y: 10, width: 20, height: 20)
        let img = solid()

        var expiring = VideoTrackAnalyser(
            recognizer: gappedScript([face(rect: rect, match: false)], gap: horizon))
        XCTAssertEqual(expiring.expiredTrackCount, 0, "nothing ingested yet")
        for _ in 0..<(horizon + 2) { expiring.ingest(frame: img, roster: []) }
        _ = expiring.finalize()
        XCTAssertEqual(expiring.expiredTrackCount, 1, "exactly one track aged out")

        var continuous = VideoTrackAnalyser(
            recognizer: gappedScript([face(rect: rect, match: false)], gap: horizon - 1))
        for _ in 0..<(horizon + 1) { continuous.ingest(frame: img, roster: []) }
        _ = continuous.finalize()
        XCTAssertEqual(continuous.expiredTrackCount, 0,
                       "a track that stayed inside the horizon must not be counted, or every clip reads like "
                       + "the horizon is too short")
    }

    /// THE FAIL-CLOSED WHOLE-FRAME PATH IS UNCHANGED, and it is the one this change could most easily have
    /// broken. A detector nil mints a single-observation whole-frame obscure track; it must still cover its
    /// own frame and the two after it, and must NOT start covering the picture for the whole expiry horizon —
    /// a second and a half of fully blurred video over one hiccup.
    func test_failClosedWholeFrameTrack_coverageIsUnchangedByTheHorizon() {
        let img = solid(80, 60)
        let whole = CGRect(x: 0, y: 0, width: 80, height: 60)
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        // Frame 0 fails closed; frames 1... detect normally somewhere else entirely.
        let frames: [[RecognizedFace]?] = [nil] + Array(repeating: [face(rect: box, match: false)], count: 6)
        var analyser = VideoTrackAnalyser(recognizer: ScriptedRecognizer(frames: frames))
        for _ in 0..<7 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.blurBoxes(onFrame: 0), [whole], "the fail-closed frame covers the whole frame")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 1).contains(whole), "miss 1 past it still holds")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 2).contains(whole), "miss 2 past it still holds")
        XCTAssertFalse(timeline.blurBoxes(onFrame: 3).contains(whole),
                       "past `maxHeldMisses` the whole-frame cover must STOP — holding it to the expiry "
                       + "horizon would blur the picture entirely for a second and a half over one hiccup")
        XCTAssertFalse(timeline.blurBoxes(onFrame: 6).contains(whole))
    }

    // MARK: - A70 sizing (instrumentation only)

    /// The fail-closed counter has to count the branch it names, and ONLY that branch. It is the number that
    /// most cheaply separates two clips whose Pass-2 obscure cost differs 3x: a nil from the detector puts a
    /// WHOLE-FRAME box on the frame, which is the widest box the obscurer can be handed.
    ///
    /// Both directions are asserted, because a counter that also ticked on healthy frames would make every
    /// device diag line look like a collapse and the real ones impossible to pick out.
    func test_a70_failClosedFrames_countsOnlyTheDetectorNilFrames() {
        let img = solid(80, 60)
        let box = CGRect(x: 10, y: 10, width: 20, height: 20)
        // Frame 0 detects, frame 1 fails closed, frame 2 detects again.
        let script = ScriptedRecognizer(frames: [
            [face(rect: box, match: false)],
            nil,
            [face(rect: box, match: false)],
        ])
        var analyser = VideoTrackAnalyser(recognizer: script)
        XCTAssertEqual(analyser.failClosedFrames, 0, "nothing ingested yet")
        analyser.ingest(frame: img, roster: [])
        XCTAssertEqual(analyser.failClosedFrames, 0, "a frame the detector DID decide must not be counted")
        analyser.ingest(frame: img, roster: [])
        XCTAssertEqual(analyser.failClosedFrames, 1, "the nil frame must be counted")
        analyser.ingest(frame: img, roster: [])
        XCTAssertEqual(analyser.failClosedFrames, 1,
                       "a later decided frame must not keep the counter climbing")
    }

    /// **THE GUARD THAT MATTERS FOR A70.** The counter was added to a live fail-closed path on the condition
    /// that it change nothing. Same script, run twice; the verdicts, tracks and blur boxes must be identical
    /// whether or not anybody reads the counter. If this ever goes red, the sizing changed the sizing.
    func test_a70_failClosedCounter_changesNoTimeline() {
        let img = solid(80, 60)
        func run() -> VideoTrackTimeline {
            var analyser = VideoTrackAnalyser(recognizer: ScriptedRecognizer(frames: [nil, nil]))
            analyser.ingest(frame: img, roster: [])
            analyser.ingest(frame: img, roster: [])
            return analyser.finalize()
        }
        let a = run(), b = run()
        // Track ids are fresh UUIDs per run, so compare the parts that describe BEHAVIOUR.
        XCTAssertEqual(a.tracks.count, b.tracks.count)
        XCTAssertEqual(a.tracks.map(\.verdict), b.tracks.map(\.verdict))
        for frame in 0..<2 {
            let boxes = a.blurBoxes(onFrame: frame)
            XCTAssertEqual(boxes, b.blurBoxes(onFrame: frame))
            XCTAssertFalse(boxes.isEmpty, "a fail-closed frame must still be covered")
            for box in boxes {
                XCTAssertEqual(box, CGRect(x: 0, y: 0, width: 80, height: 60),
                               "the fail-closed cover is the WHOLE FRAME, and the counter did not change it")
            }
        }
    }

    // MARK: - Persistence shape

    func test_timeline_roundTripsThroughCodable() throws {
        let track = VideoTrack(
            id: UUID(),
            observations: [
                VideoTrackObservation(frameIndex: 0, rect: CGRect(x: 1, y: 2, width: 3, height: 4),
                                      isMatch: true, similarity: 0.9, personID: personA,
                                      personName: "Ada", associationAmbiguous: false),
            ],
            personID: personA, personName: "Ada", verdict: .keep)
        let timeline = VideoTrackTimeline(tracks: [track], rosterVersionStamp: "v1")
        let data = try JSONEncoder().encode(timeline)
        let decoded = try JSONDecoder().decode(VideoTrackTimeline.self, from: data)
        XCTAssertEqual(decoded, timeline)
    }

    func test_pocketRecord_decodesLegacyWithoutVideoTracks() throws {
        // Minimal legacy-shaped JSON (no videoTracks key) must decode with videoTracks == nil.
        let id = UUID()
        let json = """
        {"id":"\(id.uuidString)","state":"undecided","createdAt":0,"savedToPhotos":false,
         "wrappedContentKey":"","originalBlob":"a","renderBlob":"b","faces":[]}
        """.data(using: .utf8)!
        // PocketRecord needs a real Date / Data — use a constructed record encode/decode instead.
        let record = PocketRecord(
            id: id, state: .undecided, createdAt: Date(timeIntervalSince1970: 0),
            decidedAt: nil, savedToPhotos: false, wrappedContentKey: Data([1]),
            originalBlob: "a", renderBlob: "b", faces: [])
        let encoded = try JSONEncoder().encode(record)
        // Strip videoTracks if present and re-decode to simulate a legacy sidecar.
        var obj = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        obj.removeValue(forKey: "videoTracks")
        let legacy = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try JSONDecoder().decode(PocketRecord.self, from: legacy)
        XCTAssertNil(decoded.videoTracks)
    }
}

// MARK: - Scripted recognizer

/// Returns a pre-scripted face list per ingest call. `nil` entries simulate detector failure.
private final class ScriptedRecognizer: VideoFrameRecognizing, @unchecked Sendable {
    private let frames: [[RecognizedFace]?]
    private var index = 0
    private let lock = NSLock()

    init(frames: [[RecognizedFace]?]) { self.frames = frames }

    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        lock.lock(); defer { lock.unlock() }
        guard index < frames.count else { return [] }
        let result = frames[index]
        index += 1
        return result
    }
}
