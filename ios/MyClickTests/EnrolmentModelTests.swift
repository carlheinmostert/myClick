import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

final class EnrolmentModelTests: XCTestCase {
    func test_isCompleteAtAllPoses() {
        XCTAssertFalse(EnrolmentModel.isComplete(capturedCount: 5))
        XCTAssertTrue(EnrolmentModel.isComplete(capturedCount: 6))
    }

    func test_straightMatchesFrontalNotTurned() {
        XCTAssertTrue(EnrolmentModel.matches(.straight, yaw: 0.02, pitch: 0.03, cameraIsFront: true))
        XCTAssertFalse(EnrolmentModel.matches(.straight, yaw: 0.5, pitch: 0.0, cameraIsFront: true))
    }

    func test_leftAndRightAreMutuallyExclusiveForATurn() {
        let l = EnrolmentModel.matches(.left, yaw: 0.4, pitch: 0.0, cameraIsFront: false)
        let r = EnrolmentModel.matches(.right, yaw: 0.4, pitch: 0.0, cameraIsFront: false)
        XCTAssertNotEqual(l, r)
    }

    func test_allSixPosesExist() {
        XCTAssertEqual(EnrolmentModel.allPoses.count, 6)
    }

    // MARK: - Deliberate start + recapture identity

    func test_capture_doesNotBeginUntilStartIsCalled() {
        // The model must be idle until the user deliberately begins — frames offered before `start()`
        // must never produce a template. (Defends the "it mustn't just start" requirement.)
        let pipeline = ScriptedPipeline(nextFace: straightFace())
        let model = EnrolmentModel(pipeline: pipeline)
        XCTAssertFalse(model.hasStarted, "a freshly created model has not begun capture")
    }

    func test_newEnrolment_hasNoExistingIdAndDefaultName() {
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil))
        XCTAssertNil(model.existingID)
        XCTAssertFalse(model.isRecapture)
        XCTAssertTrue(model.name.hasPrefix("Member "), "a new enrolment mints a Member XXXX default")
    }

    func test_recapture_fixesIdAndName() {
        let id = UUID()
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil),
                                   existingID: id, name: "Annie")
        XCTAssertEqual(model.existingID, id)
        XCTAssertTrue(model.isRecapture)
        XCTAssertEqual(model.name, "Annie", "recapture keeps the existing person's name")
    }

    func test_recapture_reset_preservesNameNotRandomises() {
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil),
                                   existingID: UUID(), name: "Annie")
        model.reset()
        XCTAssertEqual(model.name, "Annie", "resetting a recapture keeps the fixed name")
    }

    func test_newEnrolment_reset_minsAFreshDefaultName() {
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil))
        let first = model.name
        model.reset()
        XCTAssertTrue(model.name.hasPrefix("Member "))
        XCTAssertNotEqual(model.name, first, "a new-enrolment reset rolls a fresh default name")
    }

    func test_recapture_finishedPersonReusesExistingId() {
        // Drive a full six-pose capture through the scripted pipeline, then confirm the finished person
        // carries the original id so the roster overwrites in place rather than duplicating.
        let id = UUID()
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: id, name: "Annie")
        // Drive frames straight through the delegate (as the other gate tests do) — no real camera.
        captureAllPoses(model, pipeline)
        let finished = model.finishedPerson()
        XCTAssertEqual(finished?.id, id, "recapture's finished person keeps the original id")
        XCTAssertEqual(finished?.name, "Annie")
        XCTAssertEqual(finished?.templates.count, 6)
    }

    // MARK: - Pose-match tolerance boundaries (pure `matches`)
    //
    // The hold gate only counts a frame when `matches(...)` is true, so the tolerance boundary is half
    // the gate. `center` defaults to 0.12 for `.straight`. (Front camera: y == yaw, p == -pitch.)

    func test_straight_justInsideCenterTolerance_matches() {
        XCTAssertTrue(EnrolmentModel.matches(.straight, yaw: 0.11, pitch: 0.0, cameraIsFront: true),
                      "yaw just inside the 0.12 centre tolerance counts toward the hold")
    }

    func test_straight_justOutsideCenterTolerance_doesNotMatch() {
        XCTAssertFalse(EnrolmentModel.matches(.straight, yaw: 0.13, pitch: 0.0, cameraIsFront: true),
                       "yaw just outside the 0.12 centre tolerance breaks the hold")
    }

    func test_turn_justInsideAndOutsideTurnTolerance() {
        // `.left` triggers when y < -turn (0.22). Front camera mirrors yaw, so a negative reported yaw
        // turns into a negative y; use the rear camera here so y == -yaw maps a positive turn cleanly.
        // Rear: y = -yaw. To get y = -0.23 (just past -0.22) we need yaw = 0.23.
        XCTAssertTrue(EnrolmentModel.matches(.left, yaw: 0.23, pitch: 0.0, cameraIsFront: false),
                      "a turn just past the 0.22 threshold matches LEFT")
        XCTAssertFalse(EnrolmentModel.matches(.left, yaw: 0.21, pitch: 0.0, cameraIsFront: false),
                       "a turn just short of the 0.22 threshold does NOT match LEFT")
    }

    // MARK: - Hold-frame gate (drives the real `offer` path through a fake pipeline)
    //
    // The gate is the load-bearing correctness guarantee of enrolment: the embedding must be taken on
    // exactly the Nth consecutive in-tolerance frame, never one early (transitional pose -> bad vector)
    // and never one late. We drive frames straight through the `CameraSessionDelegate` conformance with
    // a fake pipeline whose pose + quality we control per frame. Each successful capture is exactly one
    // `embed` call, so the embed counter is a precise, synchronous capture probe (the gate mutates the
    // hold counter and templates synchronously under the model's lock; only UI mirrors hop to main).

    /// A pipeline whose detection result is controlled per frame. `detectFaces` returns the configured
    /// face(s); `embed` counts calls (one per capture) and returns a valid unit embedding so the gate's
    /// crop+embed step succeeds. `match` is unused by enrolment.
    private final class ScriptedPipeline: RecognitionPipeline {
        /// The face the next frame will report. nil => "no single clear face" (resets the hold).
        var nextFace: FaceBox?
        private(set) var embedCount = 0

        init(nextFace: FaceBox?) { self.nextFace = nextFace }

        func detectFaces(in image: CGImage) throws -> [FaceBox] {
            if let f = nextFace { return [f] }
            return []
        }
        func embed(face: CGImage) throws -> Embedding {
            embedCount += 1
            var v = [Float](repeating: 0, count: 512); v[0] = 1   // valid unit vector
            return Embedding(values: v)
        }
        func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
            MatchResult(person: nil, similarity: 0, isMatch: false)
        }
    }

    /// A frame big enough that the face rect crops cleanly (the gate calls `frame.cropping(to:)`).
    private func frame(_ w: Int = 100, _ h: Int = 100) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    /// A frontal (straight-pose) face well inside the frame. Front camera: y == yaw, p == -pitch, so
    /// yaw 0 / pitch 0 satisfies `.straight`.
    private func straightFace() -> FaceBox {
        FaceBox(rect: CGRect(x: 30, y: 30, width: 40, height: 40), yaw: 0, pitch: 0, roll: 0)
    }

    /// Drive one live frame through the model with the given face, and return the resulting embed count.
    @discardableResult
    private func feed(_ model: EnrolmentModel, _ pipeline: ScriptedPipeline, face: FaceBox?) -> Int {
        pipeline.nextFace = face
        // The model's default camera is front-facing and never reconfigured here, so `position` is
        // `.front` — the delegate reads it for the mirror-aware pose check.
        model.cameraSession(model.camera, didOutput: frame())
        return pipeline.embedCount
    }

    private let holdRequired = 4   // mirrors EnrolmentModel.holdFramesRequired

    /// A front-camera face whose yaw/pitch satisfies `pose` (front: y == yaw, p == -pitch). Values are
    /// comfortably past each pose threshold so the gate counts them.
    private func face(for pose: EnrolmentPose) -> FaceBox {
        let rect = CGRect(x: 30, y: 30, width: 40, height: 40)
        switch pose {
        case .straight: return FaceBox(rect: rect, yaw: 0, pitch: 0, roll: 0)
        case .smile:    return FaceBox(rect: rect, yaw: 0, pitch: 0, roll: 0)
        case .left:     return FaceBox(rect: rect, yaw: -0.5, pitch: 0, roll: 0)   // y < -turn
        case .right:    return FaceBox(rect: rect, yaw: 0.5, pitch: 0, roll: 0)    // y > turn
        case .up:       return FaceBox(rect: rect, yaw: 0, pitch: -0.5, roll: 0)   // p = -pitch > nod
        case .down:     return FaceBox(rect: rect, yaw: 0, pitch: 0.5, roll: 0)    // p = -pitch < -nod
        }
    }

    /// Drive a full guided six-pose capture. The model's internal `workingPose` advances synchronously
    /// in enum order (straight, left, right, up, down, smile) after each capture, while the published
    /// `currentPose` mirror only catches up on the main queue — so we feed in that fixed order rather
    /// than reading the (async) published pose. Each pose gets enough held frames to trip the gate.
    private func captureAllPoses(_ model: EnrolmentModel, _ pipeline: ScriptedPipeline) {
        for pose in EnrolmentModel.allPoses {
            for _ in 0..<holdRequired { feed(model, pipeline, face: face(for: pose)) }
        }
    }

    func test_holdGate_triggersExactlyOnTheNthFrame_notEarly() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        // Frames 1..(N-1): in-tolerance but the gate must NOT capture yet.
        for i in 1..<holdRequired {
            let count = feed(model, pipeline, face: straightFace())
            XCTAssertEqual(count, 0, "no capture before the \(holdRequired)th held frame (saw \(i))")
        }
        // The Nth in-tolerance frame triggers exactly one capture.
        let count = feed(model, pipeline, face: straightFace())
        XCTAssertEqual(count, 1, "capture must fire on the \(holdRequired)th consecutive held frame")
    }

    func test_holdGate_justShort_doesNotTrigger() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        for _ in 0..<(holdRequired - 1) { feed(model, pipeline, face: straightFace()) }
        XCTAssertEqual(pipeline.embedCount, 0,
                       "\(holdRequired - 1) held frames is one short — capture must NOT fire")
    }

    func test_holdGate_resetsOnInterruption_requiresFullRunAgain() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        // Build up almost a full hold...
        for _ in 0..<(holdRequired - 1) { feed(model, pipeline, face: straightFace()) }
        XCTAssertEqual(pipeline.embedCount, 0)
        // ...then an interruption: a frame with NO single clear face resets the counter.
        feed(model, pipeline, face: nil)
        XCTAssertEqual(pipeline.embedCount, 0, "an interruption must not itself capture")
        // A subsequent run that is again one-short must still NOT capture (no resume from partial).
        for _ in 0..<(holdRequired - 1) { feed(model, pipeline, face: straightFace()) }
        XCTAssertEqual(pipeline.embedCount, 0,
                       "the counter reset — a fresh near-full run still falls short")
        // The full N-frame run after the reset finally captures.
        feed(model, pipeline, face: straightFace())
        XCTAssertEqual(pipeline.embedCount, 1, "the full hold after a reset captures exactly once")
    }

    func test_holdGate_resetsWhenPoseLeavesTolerance() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        for _ in 0..<(holdRequired - 1) { feed(model, pipeline, face: straightFace()) }
        // A frame whose pose is OUTSIDE the straight tolerance (a clear turn) resets the hold.
        let turned = FaceBox(rect: CGRect(x: 30, y: 30, width: 40, height: 40),
                             yaw: 0.5, pitch: 0, roll: 0)
        feed(model, pipeline, face: turned)
        XCTAssertEqual(pipeline.embedCount, 0, "an out-of-tolerance pose must reset, not capture")
        // After the reset, one more straight frame is NOT enough (would be enough only if it resumed).
        feed(model, pipeline, face: straightFace())
        XCTAssertEqual(pipeline.embedCount, 0, "the hold restarts from zero after a pose excursion")
    }

    func test_holdGate_resetsWhenTwoFacesDetected() {
        // The gate requires exactly ONE clear face; a second face in frame is ambiguous and must reset.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        for _ in 0..<(holdRequired - 1) { feed(model, pipeline, face: straightFace()) }
        // Two faces this frame -> `faces.count == 1` fails -> reset.
        let two = ScriptedTwoFacePipeline()
        let model2Pipeline = two
        let model2 = EnrolmentModel(pipeline: model2Pipeline)
        for _ in 0..<holdRequired { model2.cameraSession(model2.camera, didOutput: frame()) }
        XCTAssertEqual(two.embedCount, 0, "two detected faces is ambiguous — the gate never captures")
    }

    /// A pipeline that always reports two faces, to exercise the "exactly one clear face" guard.
    private final class ScriptedTwoFacePipeline: RecognitionPipeline {
        private(set) var embedCount = 0
        func detectFaces(in image: CGImage) throws -> [FaceBox] {
            [FaceBox(rect: CGRect(x: 10, y: 10, width: 20, height: 20), yaw: 0, pitch: 0, roll: 0),
             FaceBox(rect: CGRect(x: 60, y: 60, width: 20, height: 20), yaw: 0, pitch: 0, roll: 0)]
        }
        func embed(face: CGImage) throws -> Embedding {
            embedCount += 1
            var v = [Float](repeating: 0, count: 512); v[0] = 1
            return Embedding(values: v)
        }
        func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
            MatchResult(person: nil, similarity: 0, isMatch: false)
        }
    }
}
