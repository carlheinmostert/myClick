import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// Sampled-recognition Pass 1 (spec `video-develop-sampled-recognition`): the cheap LOCALISE-every-frame /
/// sampled deep-AUDIT behaviour layered on top of `VideoTrackAnalyser`. Uses scripted, call-counting doubles
/// so these tests never touch Vision / CoreML. The recognizer's call count IS the deep-audit count, so a test
/// proves sampling happened by asserting fewer deep calls than frames — while fail-closed coverage holds.
final class VideoTrackAnalyserSamplingTests: XCTestCase {

    private let personA = UUID()

    // Boxes chosen for specific IoU relationships (see inline notes in each test).
    private let boxA = CGRect(x: 10, y: 10, width: 20, height: 20)
    private let boxFar = CGRect(x: 60, y: 40, width: 20, height: 20)   // IoU 0 with boxA

    private func solid(_ w: Int = 80, _ h: Int = 60) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    private func face(_ rect: CGRect, match: Bool, id: UUID? = nil, name: String? = nil,
                      sim: Double = 0.8) -> RecognizedFace {
        RecognizedFace(rect: rect, isMatch: match, personName: match ? (name ?? "A") : nil,
                       similarity: sim, personID: match ? id : nil)
    }

    /// Run `frames` ingests (one localiser entry per frame) and return the finalized timeline plus doubles.
    private func run(localiser frames: [[CGRect]?],
                     recognizer perAudit: [[RecognizedFace]?],
                     interval: Int) -> (VideoTrackTimeline, CountingLocaliser, CountingRecognizer) {
        let loc = CountingLocaliser(perFrame: frames)
        let rec = CountingRecognizer(perCall: perAudit)
        var analyser = VideoTrackAnalyser(recognizer: rec, localiser: loc, auditIntervalFrames: interval)
        let img = solid()
        for _ in frames.indices { analyser.ingest(frame: img, roster: []) }
        return (analyser.finalize(), loc, rec)
    }

    // MARK: - Sampling actually samples (cheap every frame, deep only on demand)

    func test_stableScene_deepAuditsOnceThenCoasts_localiserRunsEveryFrame() {
        // 4 stable frames, timer floor far away ⇒ only frame 0 audits; 1,2,3 coast on the cheap localiser.
        let (_, loc, rec) = run(localiser: [[boxA], [boxA], [boxA], [boxA]],
                                recognizer: [[face(boxA, match: false)]], interval: 1000)
        XCTAssertEqual(loc.calls, 4, "cheap localiser must run on EVERY frame")
        XCTAssertEqual(rec.calls, 1, "deep audit must run only once on a stable scene (sampling)")
    }

    // MARK: - Fail-closed default across a coast

    func test_coastFrames_withNoConfidentMatch_areObscuredEveryFrame() {
        // Deep audit sees only a stranger; the coasted frames (cheap-localised only) MUST still obscure.
        let (timeline, _, rec) = run(localiser: [[boxA], [boxA], [boxA]],
                                     recognizer: [[face(boxA, match: false)]], interval: 1000)
        XCTAssertEqual(rec.calls, 1)
        XCTAssertEqual(timeline.tracks.filter { $0.verdict == .keep }.count, 0, "stranger must never be kept")
        for f in 0..<3 {
            XCTAssertEqual(timeline.blurBoxes(onFrame: f).count, 1, "coast frame \(f) must obscure the face")
        }
    }

    func test_confidentMatch_isCarriedAcrossCoastFrames() {
        // A confident match on the audit frame keeps the track clear across the coasted frames (the speed-up).
        let (timeline, _, rec) = run(localiser: [[boxA], [boxA], [boxA]],
                                     recognizer: [[face(boxA, match: true, id: personA, name: "Ada")]],
                                     interval: 1000)
        XCTAssertEqual(rec.calls, 1)
        let kept = timeline.tracks.first { $0.verdict == .keep }
        XCTAssertEqual(kept?.personID, personA)
        for f in 0..<3 {
            XCTAssertTrue(timeline.blurBoxes(onFrame: f).isEmpty, "kept person must stay clear on coast frame \(f)")
        }
    }

    // MARK: - Change cues force a deep audit

    func test_timerFloor_forcesAudit_atLeastEveryInterval() {
        // Perfectly stable scene, interval 2 ⇒ audits at 0, 2, 4 (floor), coasts at 1, 3.
        let (_, _, rec) = run(localiser: Array(repeating: [boxA], count: 5),
                              recognizer: [[face(boxA, match: false)]], interval: 2)
        XCTAssertEqual(rec.calls, 3, "the ~1s timer floor must force a re-audit every `interval` frames")
    }

    func test_faceCountChange_forcesAudit() {
        // count 1 → 2 at frame 2 is a cue; frames 1 and 3 are stable ⇒ audits at 0 and 2 only. The frame-2 audit
        // returns BOTH faces so the new one gets a track and frame 3 can genuinely coast.
        let (_, _, rec) = run(localiser: [[boxA], [boxA], [boxA, boxFar], [boxA, boxFar]],
                              recognizer: [[face(boxA, match: false)],
                                           [face(boxA, match: false), face(boxFar, match: false)]],
                              interval: 1000)
        XCTAssertEqual(rec.calls, 2, "a face-count change must force a deep audit")
    }

    func test_newFace_brokenContinuity_forcesAudit() {
        // Count stays 1 but the box jumps far (IoU ≈ 0 with the open track) ⇒ new-face / broken-continuity cue.
        let (_, _, rec) = run(localiser: [[boxA], [boxFar]],
                              recognizer: [[face(boxA, match: false)]], interval: 1000)
        XCTAssertEqual(rec.calls, 2, "a face attaching to no existing track must force a deep audit")
    }

    func test_bigMotion_forcesAudit() {
        // boxMotion overlaps boxA with IoU ≈ 0.43: continues the track (≥ continueIoU 0.3) but below the
        // motion floor (0.5) ⇒ big-motion cue.
        let boxMotion = CGRect(x: 18, y: 10, width: 20, height: 20)
        let (_, _, rec) = run(localiser: [[boxA], [boxMotion]],
                              recognizer: [[face(boxA, match: false)]], interval: 1000)
        XCTAssertEqual(rec.calls, 2, "a large frame-to-frame box move must force a deep audit")
    }

    func test_crossing_twoBoxesOverlapping_forcesAudit() {
        // Two well-separated tracks whose boxes converge to mutual IoU ≈ 0.54 (> crossingIoU 0.35) while each
        // still continues its own track strongly (no motion cue) ⇒ the crossing (pairwise-overlap) cue fires.
        let b1 = CGRect(x: 10, y: 10, width: 20, height: 20)
        let b2 = CGRect(x: 24, y: 10, width: 20, height: 20)      // mutual IoU with b1 ≈ 0.18 (no cross yet)
        let b1n = CGRect(x: 14, y: 10, width: 20, height: 20)     // continues b1 (IoU 0.67)
        let b2n = CGRect(x: 20, y: 10, width: 20, height: 20)     // continues b2 (IoU 0.67); b1n∩b2n ≈ 0.54
        let (_, _, rec) = run(localiser: [[b1, b2], [b1n, b2n]],
                              recognizer: [[face(b1, match: false), face(b2, match: false)]], interval: 1000)
        XCTAssertEqual(rec.calls, 2, "two tracks crossing (mutually overlapping) must force a deep audit")
    }

    // MARK: - Backtrack on a cheap-pass miss (whole-frame obscure the coasted gap)

    func test_cheapMissCaughtByAudit_wholeFrameObscuresTheCoastedGap() {
        // interval 3 ⇒ audit at 0 and 3 (floor); 1,2 coast. At frame 3 the deep detector finds boxFar, which
        // the cheap pass did NOT localise (cheap = [boxA] only) ⇒ the coasted gap (frames 1,2) is untrustworthy
        // and must be whole-frame obscured.
        let full = CGRect(x: 0, y: 0, width: 80, height: 60)   // matches solid(80,60)
        let (timeline, _, rec) = run(
            localiser: [[boxA], [boxA], [boxA], [boxA]],
            recognizer: [[face(boxA, match: false)],
                         [face(boxA, match: false), face(boxFar, match: false)]],
            interval: 3)
        XCTAssertEqual(rec.calls, 2, "audits at frame 0 and the frame-3 floor")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 1).contains(full),
                      "a caught cheap-miss must whole-frame obscure coasted frame 1")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 2).contains(full),
                      "a caught cheap-miss must whole-frame obscure coasted frame 2")
    }

    func test_cheapAndDeepAgree_noWholeFrameObscure() {
        // Same cadence, but the deep audit finds exactly what the cheap pass localised ⇒ no miss, no gap obscure.
        let full = CGRect(x: 0, y: 0, width: 80, height: 60)
        let (timeline, _, _) = run(
            localiser: [[boxA], [boxA], [boxA], [boxA]],
            recognizer: [[face(boxA, match: false)]],
            interval: 3)
        XCTAssertFalse(timeline.blurBoxes(onFrame: 1).contains(full),
                       "no cheap-miss ⇒ coasted frames keep their per-face obscure, not a whole-frame one")
        XCTAssertFalse(timeline.blurBoxes(onFrame: 2).contains(full))
    }

    // MARK: - Detector errors (cheap + deep) fail closed

    func test_cheapDetectorError_wholeFrameObscures_andSkipsDeepAudit() {
        let (timeline, _, rec) = run(localiser: [nil], recognizer: [[face(boxA, match: false)]], interval: 1000)
        XCTAssertEqual(rec.calls, 0, "a cheap detector error must not run the deep audit")
        XCTAssertEqual(timeline.blurBoxes(onFrame: 0), [CGRect(x: 0, y: 0, width: 80, height: 60)],
                       "a cheap detector error must whole-frame obscure that frame")
    }

    func test_deepDetectorError_onAuditFrame_wholeFrameObscures() {
        // Frame 0 forces an audit; the deep recognizer throws (nil) ⇒ whole-frame obscure (fail-closed).
        let (timeline, _, rec) = run(localiser: [[boxA]], recognizer: [nil], interval: 1000)
        XCTAssertEqual(rec.calls, 1)
        XCTAssertEqual(timeline.blurBoxes(onFrame: 0), [CGRect(x: 0, y: 0, width: 80, height: 60)],
                       "a deep detector error on an audit frame must whole-frame obscure")
    }

    // MARK: - Back-compat: no localiser ⇒ deep audit on every frame (original behaviour)

    func test_noLocaliser_deepAuditsEveryFrame() {
        let rec = CountingRecognizer(perCall: [[face(boxA, match: false)]])
        var analyser = VideoTrackAnalyser(recognizer: rec)   // localiser defaults to nil
        let img = solid()
        for _ in 0..<5 { analyser.ingest(frame: img, roster: []) }
        _ = analyser.finalize()
        XCTAssertEqual(rec.calls, 5, "with no cheap sensor, Pass 1 must deep-audit every frame (original path)")
    }
}

// MARK: - Call-counting doubles

/// Cheap localiser double: returns a scripted `[CGRect]?` per frame (past the end ⇒ `[]`) and counts calls.
private final class CountingLocaliser: VideoFrameLocating, @unchecked Sendable {
    private let perFrame: [[CGRect]?]
    private(set) var calls = 0
    private var index = 0
    private let lock = NSLock()
    init(perFrame: [[CGRect]?]) { self.perFrame = perFrame }
    func locate(in image: CGImage) -> [CGRect]? {
        lock.lock(); defer { lock.unlock() }
        calls += 1
        let r = index < perFrame.count ? perFrame[index] : []
        index += 1
        return r
    }
}

/// Deep recognizer double: returns a scripted `[RecognizedFace]?` per AUDIT call (past the end ⇒ repeats the
/// last entry) and counts calls. The call count equals the number of deep audits Pass 1 actually ran.
private final class CountingRecognizer: VideoFrameRecognizing, @unchecked Sendable {
    private let perCall: [[RecognizedFace]?]
    private(set) var calls = 0
    private let lock = NSLock()
    init(perCall: [[RecognizedFace]?]) { self.perCall = perCall.isEmpty ? [[]] : perCall }
    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        lock.lock(); defer { lock.unlock() }
        let i = min(calls, perCall.count - 1)
        calls += 1
        return perCall[i]
    }
}
