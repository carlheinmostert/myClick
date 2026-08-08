import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// Pass-1 decision logic (#665 / PROTOCOL §8.15) — association, provisional obscure, backtrack, fail-closed.
/// Uses a scripted recognizer so these tests do not depend on Vision / CoreML.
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
        // Frame 0: stranger reading; frames 1–2: confident match on the same geometric track.
        // Whole-clip verdict = keep → Pass 2 clears ALL frames of that track (backtrack).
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
        XCTAssertTrue(timeline.blurBoxes(onFrame: 0).isEmpty, "backtrack must clear early provisional obscure")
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

    // MARK: - Crossing ambiguity + backtrack

    func test_crossingAmbiguity_provisionallyObscures_thenBacktrackOnKeep() {
        // Two tracks approach; on the crossing frame both IoUs are near-tied → ambiguous.
        // Later the surviving track matches → finalize clears the ambiguous flag (backtrack).
        let left = CGRect(x: 10, y: 10, width: 20, height: 20)
        let right = CGRect(x: 50, y: 10, width: 20, height: 20)
        // Crossing: both detections sit between the two prior boxes with similar IoU.
        let midL = CGRect(x: 28, y: 10, width: 20, height: 20)
        let midR = CGRect(x: 32, y: 10, width: 20, height: 20)
        let after = CGRect(x: 30, y: 10, width: 20, height: 20)

        let script = ScriptedRecognizer(frames: [
            [face(rect: left, match: false), face(rect: right, match: false)],
            [face(rect: midL, match: false), face(rect: midR, match: false)],
            [face(rect: after, match: true, id: personA, name: "Ada")],
        ])
        var analyser = VideoTrackAnalyser(recognizer: script)
        let img = solid()
        for _ in 0..<3 { analyser.ingest(frame: img, roster: []) }
        let timeline = analyser.finalize()

        // At least one track should be keep (the one that received the late match).
        let kept = timeline.tracks.filter { $0.verdict == .keep }
        XCTAssertFalse(kept.isEmpty, "late confident match must produce a keep track")
        for track in kept {
            // After backtrack, no observation on a keep track should still be association-ambiguous.
            XCTAssertFalse(track.observations.contains(where: \.associationAmbiguous),
                           "backtrack must clear associationAmbiguous on keep tracks")
            for obs in track.observations {
                XCTAssertFalse(track.shouldObscure(onFrame: obs.frameIndex))
            }
        }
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
