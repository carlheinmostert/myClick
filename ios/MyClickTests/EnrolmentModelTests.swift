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
        // Drive a full six-pose capture through the Accept/Retake gate, then confirm the finished person
        // carries the original id so the roster overwrites in place rather than duplicating.
        let id = UUID()
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: id, name: "Annie")
        captureAllPoses(model, pipeline)
        let finished = model.finishedPerson()
        XCTAssertEqual(finished?.id, id, "recapture's finished person keeps the original id")
        XCTAssertEqual(finished?.name, "Annie")
        XCTAssertEqual(finished?.captures.count, 6)
    }

    // MARK: - Pose-match tolerance boundaries (pure `matches`)
    //
    // `matches(...)` is the pure pose-classification predicate the live guidance + composite score read.
    // It is no longer a capture gate (capture is the manual shutter), but the tolerance boundaries it
    // encodes still drive whether a pose reads as on-target, so they stay under test. `center` defaults
    // to 0.12 for `.straight`. (Front camera: y == yaw, p == -pitch.)

    func test_straight_justInsideCenterTolerance_matches() {
        XCTAssertTrue(EnrolmentModel.matches(.straight, yaw: 0.11, pitch: 0.0, cameraIsFront: true),
                      "yaw just inside the 0.12 centre tolerance reads as on-target straight")
    }

    func test_straight_justOutsideCenterTolerance_doesNotMatch() {
        XCTAssertFalse(EnrolmentModel.matches(.straight, yaw: 0.13, pitch: 0.0, cameraIsFront: true),
                       "yaw just outside the 0.12 centre tolerance breaks the straight match")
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

    // MARK: - Manual shutter + Accept/Retake gate (drives the real capture path through a fake pipeline)
    //
    // The capture model is a deliberate manual shutter followed by a per-pose Accept/Retake review gate
    // (auto-capture-on-hold was removed — Refs #42). The flow under test is:
    //
    //   1. `captureNow()` runs the capture pipeline (detect -> align -> embed -> score) on the latest live
    //      frame and FREEZES the result into PENDING (`pendingCapture` / `pendingSnapshot`). It does NOT
    //      commit to `captures` and does NOT advance the pose.
    //   2. `acceptPending()` COMMITS the frozen capture to `captures`, advances to the next unfilled pose,
    //      and clears the transient `pendingSnapshot`.
    //   3. `retakePending()` DISCARDS the frozen capture without committing, keeping the same working pose.
    //
    // `captures` reaches the six-pose completion only by six accepted poses. Each `captureNow()` is exactly
    // one `embed` call, so the embed counter is a precise capture probe. `captures` + `pendingCapture` are
    // mutated synchronously under the model's lock; the @Published mirrors (`pendingSnapshot`, `captured`,
    // ...) hop to main, so the helpers drain the main queue before asserting on a published value.

    /// A pipeline whose detection result is controlled per frame. `detectFaces` returns the configured
    /// face(s); `embed` counts calls (one per accepted-or-retaken shutter tap) and returns a valid unit
    /// embedding so the capture pipeline's crop+embed step succeeds. `match` is unused by enrolment.
    private final class ScriptedPipeline: RecognitionPipeline {
        /// The face the next frame will report. nil => "no single clear face".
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

    /// A frame big enough that the face rect crops cleanly (the alignment step squares + crops the box).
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

    /// Drain pending `DispatchQueue.main.async` work so an assertion sees the published mirrors
    /// (`pendingSnapshot`, `captured`, `currentPose`, ...) the model hops to main. XCTest runs on the
    /// main thread, so spinning the run loop briefly lets those blocks execute.
    private func drainMain() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }

    /// Arm the model the way the UI does: pick a camera (front, the default) and tap Start. Without this
    /// `captureNow()` is a no-op (capture is gated on a deliberate, consented arm — `isCapturing`).
    private func arm(_ model: EnrolmentModel) {
        model.selectCamera(.myself)
        model.start()
    }

    /// Push one live frame through the delegate so the model has a `latestFrame` for the manual shutter.
    /// The model's default camera is front-facing and never reconfigured here, so `position` is `.front`.
    private func pushFrame(_ model: EnrolmentModel, _ pipeline: ScriptedPipeline, face: FaceBox?) {
        pipeline.nextFace = face
        model.cameraSession(model.camera, didOutput: frame())
    }

    /// Drive ONE manual capture for the given pose and COMMIT it via the Accept gate. Pushes a frame so
    /// `latestFrame` is set, taps the shutter (`captureNow` -> PENDING, one embed), then accepts (commit
    /// to `captures`, advance pose). Drains main so the published mirrors settle. Returns the embed count.
    @discardableResult
    private func captureAndAccept(_ model: EnrolmentModel, _ pipeline: ScriptedPipeline, face: FaceBox) -> Int {
        pushFrame(model, pipeline, face: face)
        model.captureNow()
        drainMain()
        model.acceptPending()
        drainMain()
        return pipeline.embedCount
    }

    /// A front-camera face whose yaw/pitch satisfies `pose` (front: y == yaw, p == -pitch). The capture
    /// path scores against the pose target but never rejects on pose, so any clear face captures; the
    /// per-pose values keep the stored capture's pose realistic. Values are comfortably past each
    /// threshold.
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

    /// Drive a full guided six-pose capture under the Accept/Retake gate. The working pose advances to the
    /// first unfilled pose on each accept, so feeding all six poses (in enum order) accepts one capture per
    /// pose and reaches completion. Each pose is a single shutter tap + Accept.
    private func captureAllPoses(_ model: EnrolmentModel, _ pipeline: ScriptedPipeline) {
        arm(model)
        for pose in EnrolmentModel.allPoses {
            captureAndAccept(model, pipeline, face: face(for: pose))
        }
    }

    func test_captureNow_freezesPendingButDoesNotCommit() {
        // The shutter tap runs the capture pipeline (one embed) and freezes the result into PENDING. It
        // must NOT commit to `captures` until the operator accepts — the review gate is between them.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: straightFace())
        model.captureNow()
        drainMain()
        XCTAssertEqual(pipeline.embedCount, 1, "the shutter runs the capture pipeline exactly once")
        XCTAssertNotNil(model.pendingSnapshot, "the captured frame is frozen for review (PENDING)")
        XCTAssertNotNil(model.pendingScore, "the frozen capture surfaces its score on the review gate")
        XCTAssertTrue(model.captured.isEmpty, "a pending capture is NOT yet committed to the set")
        XCTAssertNil(model.finishedPerson(), "one pending, uncommitted pose is not a finished person")
    }

    func test_captureNow_isNoOpUntilArmed() {
        // Before Start, the shutter must do nothing — no detection, no embed, no pending frame.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        pushFrame(model, pipeline, face: straightFace())   // frame arrives, but capture is not armed
        model.captureNow()
        drainMain()
        XCTAssertEqual(pipeline.embedCount, 0, "no capture pipeline runs before the model is armed")
        XCTAssertNil(model.pendingSnapshot, "nothing is frozen for review before Start")
    }

    func test_acceptPending_commitsTheFrozenFrameToCaptures() {
        // Accept moves the frozen pending capture into the committed set and advances the working pose.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))
        model.captureNow()
        drainMain()
        XCTAssertTrue(model.captured.isEmpty, "still uncommitted while pending")
        model.acceptPending()
        drainMain()
        XCTAssertEqual(model.captured.count, 1, "accept commits exactly one pose to the set")
        XCTAssertTrue(model.captured.contains(.straight), "the committed pose is the one that was captured")
        XCTAssertNotNil(model.captureScore(for: .straight), "the committed pose carries its stored score")
        XCTAssertEqual(model.currentPose, .left, "accept advances to the first unfilled pose (LEFT)")
    }

    func test_acceptPending_clearsPendingSnapshot_adr0004() {
        // ADR-0004 invariant: the transient review frame is held in memory only and MUST be nil after the
        // decision. On accept the frame is moved into the kept per-pose snapshots, and `pendingSnapshot`
        // (the review frame) is cleared.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))
        model.captureNow()
        drainMain()
        XCTAssertNotNil(model.pendingSnapshot, "the frame is frozen while the decision is pending")
        model.acceptPending()
        drainMain()
        XCTAssertNil(model.pendingSnapshot, "ADR-0004: pendingSnapshot is nil after accept")
        XCTAssertNil(model.pendingScore, "the review score clears with the frame on accept")
    }

    func test_retakePending_discardsWithoutCommitting() {
        // Retake drops the frozen capture without committing it, and leaves the working pose unchanged so
        // the operator re-shoots the SAME pose. No pose is added to the set.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))
        model.captureNow()
        drainMain()
        XCTAssertNotNil(model.pendingSnapshot, "a capture is pending before the retake")
        model.retakePending()
        drainMain()
        XCTAssertTrue(model.captured.isEmpty, "retake commits nothing to the set")
        XCTAssertNil(model.captureScore(for: .straight), "no stored capture survives a retake")
        XCTAssertEqual(model.currentPose, .straight, "retake keeps the same working pose to re-shoot")
        XCTAssertNil(model.finishedPerson(), "a retaken pose leaves the enrolment incomplete")
    }

    func test_retakePending_clearsPendingSnapshot_adr0004() {
        // ADR-0004 invariant: on retake the in-memory review frame is zeroed the instant the operator decides.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))
        model.captureNow()
        drainMain()
        XCTAssertNotNil(model.pendingSnapshot, "the frame is frozen while the decision is pending")
        model.retakePending()
        drainMain()
        XCTAssertNil(model.pendingSnapshot, "ADR-0004: pendingSnapshot is nil after retake")
        XCTAssertNil(model.pendingScore, "the review score clears with the frame on retake")
    }

    func test_reset_clearsPendingSnapshot_adr0004() {
        // ADR-0004 invariant: starting a fresh person zeroes every in-memory captured frame, including the
        // transient review frame. After reset `pendingSnapshot` must be nil even if a capture was pending.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))
        model.captureNow()
        drainMain()
        XCTAssertNotNil(model.pendingSnapshot, "a capture is pending before the reset")
        model.reset()
        drainMain()
        XCTAssertNil(model.pendingSnapshot, "ADR-0004: pendingSnapshot is nil after reset")
        XCTAssertNil(model.pendingScore, "the review score clears on reset")
        XCTAssertTrue(model.captured.isEmpty, "reset clears the captured set")
    }

    func test_sixAcceptedPoses_reachCompletion() {
        // The set reaches the six-pose completion only by six accepted poses; one embed per shutter tap.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        captureAllPoses(model, pipeline)
        XCTAssertEqual(pipeline.embedCount, 6, "one embed per accepted pose, six poses")
        XCTAssertEqual(model.captured.count, 6, "all six poses are committed")
        let finished = model.finishedPerson()
        XCTAssertNotNil(finished, "six accepted poses make a finished person")
        XCTAssertEqual(finished?.captures.count, 6)
    }

    func test_captureNow_withNoClearFace_doesNotCapture() {
        // The shutter requires exactly one clear face with a pose; with no face it must NOT fabricate a
        // template (fail loud, capture nothing, nothing pending).
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: nil)   // no single clear face this frame
        model.captureNow()
        drainMain()
        XCTAssertEqual(pipeline.embedCount, 0, "no clear face -> no embed, no capture")
        XCTAssertNil(model.pendingSnapshot, "no clear face -> nothing frozen for review")
    }

    func test_captureNow_withTwoFaces_doesNotCapture() {
        // The shutter requires EXACTLY one clear face; a second face in frame is ambiguous and must not
        // capture. (`captureNow` reads the latest frame, so the frame is pushed via a two-face pipeline.)
        let two = ScriptedTwoFacePipeline()
        let model = EnrolmentModel(pipeline: two)
        model.selectCamera(.myself)
        model.start()
        model.cameraSession(model.camera, didOutput: frame())   // stash a latest frame (two faces)
        model.captureNow()
        drainMain()
        XCTAssertEqual(two.embedCount, 0, "two detected faces is ambiguous — the shutter never captures")
        XCTAssertNil(model.pendingSnapshot, "two faces -> nothing frozen for review")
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
