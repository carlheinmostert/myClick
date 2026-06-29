import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// Tests for the continuous-harvest enrolment model. The capture interaction is no longer a manual
/// shutter + Accept/Retake gate — the camera runs and slots fill themselves as qualifying frames arrive,
/// gated by RecognitionKit's `CaptureQualityScorer` composite. These tests drive frames through the
/// camera delegate (the same entry point real frames use) and assert on the resulting slot fills, phase
/// transitions, targeted recapture, confirm, and the ADR-0004 in-memory zeroing invariant.
final class EnrolmentModelTests: XCTestCase {

    // MARK: - Pure pose math (unchanged predicates the harvest loop reads)

    func test_isCompleteAtAllPoses() {
        // The grid is now the 9 angular cells (3x3, diagonals included) + smile = 10 cells.
        let n = EnrolmentModel.allPoses.count
        XCTAssertFalse(EnrolmentModel.isComplete(filledCount: n - 1))
        XCTAssertTrue(EnrolmentModel.isComplete(filledCount: n))
    }

    func test_gridHasTenCells_nineAngularPlusSmile() {
        // Coverage-grid design §4/§9: 9 angular cells (straight, 4 cardinals, 4 diagonals) + smile.
        XCTAssertEqual(EnrolmentModel.allPoses.count, 10)
        let diagonals = EnrolmentModel.allPoses.filter(\.isDiagonal)
        XCTAssertEqual(Set(diagonals), [.upLeft, .upRight, .downLeft, .downRight],
                       "the four diagonals are present and flagged isDiagonal")
        // straight stays the FIRST cell (canonical order is load-bearing for capture order) and smile LAST.
        XCTAssertEqual(EnrolmentModel.allPoses.first, .straight)
        XCTAssertEqual(EnrolmentModel.allPoses.last, .smile)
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

    func test_straight_justInsideCenterTolerance_matches() {
        XCTAssertTrue(EnrolmentModel.matches(.straight, yaw: 0.11, pitch: 0.0, cameraIsFront: true),
                      "yaw just inside the 0.12 centre tolerance reads as on-target straight")
    }

    func test_straight_justOutsideCenterTolerance_doesNotMatch() {
        XCTAssertFalse(EnrolmentModel.matches(.straight, yaw: 0.13, pitch: 0.0, cameraIsFront: true),
                       "yaw just outside the 0.12 centre tolerance breaks the straight match")
    }

    func test_turn_usesThreeQuarterTurnThreshold() {
        // `.left` triggers when y < -turn (the three-quarter turnThreshold, 0.32). Rear camera: y = -yaw,
        // so yaw = 0.33 -> y = -0.33 (just past -0.32) matches; yaw = 0.31 -> y = -0.31 does not.
        XCTAssertTrue(EnrolmentModel.matches(.left, yaw: 0.33, pitch: 0.0, cameraIsFront: false),
                      "a turn just past the 0.32 three-quarter threshold matches LEFT")
        XCTAssertFalse(EnrolmentModel.matches(.left, yaw: 0.31, pitch: 0.0, cameraIsFront: false),
                       "a turn just short of the 0.32 three-quarter threshold does NOT match LEFT")
    }

    // MARK: - Diagonal pose math (coverage-grid design §4/§6)

    /// A diagonal must clear BOTH the yaw gate AND the pitch gate, with the matching signs. Rear camera:
    /// y = -yaw, p = -pitch. downLeft wants y < -diagYawGate (a left turn) AND p < -diagPitchGate (a down
    /// nod). A combined turn-and-nod satisfies it.
    func test_diagonal_requiresBothTurnAndNod() {
        // yaw 0.5 -> y = -0.5 (left, past -0.20); pitch -0.4 -> p = 0.4 ... wait, signs:
        // For downLeft on rear we need a left turn (y negative) and a down nod (p negative).
        // y = -yaw so yaw = 0.5 -> y = -0.5 (left). p = -pitch so pitch = 0.4 -> p = -0.4 (down).
        XCTAssertTrue(EnrolmentModel.matches(.downLeft, yaw: 0.5, pitch: 0.4, cameraIsFront: false),
                      "a clear left-and-down pose satisfies downLeft")
        XCTAssertTrue(EnrolmentModel.matches(.upRight, yaw: -0.5, pitch: -0.4, cameraIsFront: false),
                      "a clear right-and-up pose satisfies upRight (rear: yaw<0 -> right, pitch<0 -> up)")
    }

    /// A LEVEL profile (turn only, no nod) must NOT satisfy any diagonal — that is the gap that left the
    /// diagonal cells stuck at 0.33 on the bench, and the whole reason the diagonal tests both axes.
    func test_diagonal_levelProfileDoesNotMatchDiagonal() {
        // A pure left turn (rear): yaw 0.5 -> y = -0.5 (left), pitch 0 -> p = 0 (no nod).
        XCTAssertFalse(EnrolmentModel.matches(.downLeft, yaw: 0.5, pitch: 0.0, cameraIsFront: false),
                       "a level left profile (no down nod) does not satisfy downLeft")
        XCTAssertFalse(EnrolmentModel.matches(.upLeft, yaw: 0.5, pitch: 0.0, cameraIsFront: false),
                       "a level left profile (no up nod) does not satisfy upLeft")
    }

    /// A pure NOD (nod only, no turn) must NOT satisfy any diagonal either.
    func test_diagonal_pureNodDoesNotMatchDiagonal() {
        // A pure down nod (rear): yaw 0 -> y = 0 (no turn), pitch 0.4 -> p = -0.4 (down).
        XCTAssertFalse(EnrolmentModel.matches(.downLeft, yaw: 0.0, pitch: 0.4, cameraIsFront: false),
                       "a pure down nod (no turn) does not satisfy downLeft")
        XCTAssertFalse(EnrolmentModel.matches(.downRight, yaw: 0.0, pitch: 0.4, cameraIsFront: false),
                       "a pure down nod (no turn) does not satisfy downRight")
    }

    /// Targets are the combined yaw+pitch the score (`poseQuality`) homes on, with the correct signs in the
    /// transformed space (yaw<0 LEFT, yaw>0 RIGHT, pitch>0 UP, pitch<0 DOWN).
    func test_diagonalTargets_haveCombinedSignedYawAndPitch() {
        let ul = EnrolmentModel.target(for: .upLeft)
        XCTAssertLessThan(ul.y, 0, "upLeft target turns left (yaw < 0)")
        XCTAssertGreaterThan(ul.p, 0, "upLeft target tips up (pitch > 0)")
        let dr = EnrolmentModel.target(for: .downRight)
        XCTAssertGreaterThan(dr.y, 0, "downRight target turns right (yaw > 0)")
        XCTAssertLessThan(dr.p, 0, "downRight target tips down (pitch < 0)")
    }

    // MARK: - Smile gate (Refs #88)

    /// `smileSatisfied` accepts a face whose mouth-derived smile signal clears the threshold, rejects one
    /// below it, and treats the on-threshold value as acceptable (>=).
    func test_smileSatisfied_honoursThreshold() {
        let frontal = CGRect(x: 40, y: 40, width: 100, height: 100)
        let strongSmile = FaceBox(rect: frontal, yaw: 0, pitch: 0, roll: 0, smile: 0.9)
        let neutral     = FaceBox(rect: frontal, yaw: 0, pitch: 0, roll: 0, smile: 0.1)
        let onThreshold = FaceBox(rect: frontal, yaw: 0, pitch: 0, roll: 0,
                                  smile: EnrolmentModel.smileThreshold)
        XCTAssertTrue(EnrolmentModel.smileSatisfied(strongSmile), "a clear smile clears the gate")
        XCTAssertFalse(EnrolmentModel.smileSatisfied(neutral), "a neutral mouth does NOT clear the gate")
        XCTAssertTrue(EnrolmentModel.smileSatisfied(onThreshold), "the threshold value itself is accepted (>=)")
    }

    /// Graceful fallback: when the landmarks pass produced no mouth region (`smile == nil`), the smile gate
    /// fails closed — an unmeasurable face is not accepted as a smile (it just doesn't qualify; the loop
    /// keeps hunting and other slots fill normally).
    func test_smileSatisfied_nilSignalFailsClosed() {
        let noLandmarks = FaceBox(rect: CGRect(x: 40, y: 40, width: 100, height: 100),
                                  yaw: 0, pitch: 0, roll: 0, smile: nil)
        XCTAssertFalse(EnrolmentModel.smileSatisfied(noLandmarks),
                       "a frame with no mouth landmarks must not bank as a smile")
    }

    /// The full slot gate: the `.smile` slot requires BOTH the frontal pose AND a verified smile, so a
    /// neutral frontal face is rejected for `.smile` while still being accepted for `.straight` (pose-only).
    /// This is the core of #88 — the two frontal slots are no longer interchangeable.
    func test_slotAccepts_smileRequiresAnActualSmile_straightDoesNot() {
        let frontal = CGRect(x: 40, y: 40, width: 100, height: 100)
        let neutral = FaceBox(rect: frontal, yaw: 0, pitch: 0, roll: 0, smile: 0.1)
        let smiling = FaceBox(rect: frontal, yaw: 0, pitch: 0, roll: 0, smile: 0.9)

        XCTAssertFalse(EnrolmentModel.slotAccepts(.smile, face: neutral, yaw: 0, pitch: 0, cameraIsFront: true),
                       "a neutral frontal face must NOT be accepted as a smile")
        XCTAssertTrue(EnrolmentModel.slotAccepts(.smile, face: smiling, yaw: 0, pitch: 0, cameraIsFront: true),
                      "a smiling frontal face IS accepted as a smile")
        XCTAssertTrue(EnrolmentModel.slotAccepts(.straight, face: neutral, yaw: 0, pitch: 0, cameraIsFront: true),
                      "the straight slot stays pose-only — a neutral frontal face still fills it")
    }

    // MARK: - Subject isolation (PROTOCOL.md §4.1, slice b1)

    /// A standard 1000x1000 enrolment frame for these geometry-only cases. `FaceBox.rect` is in source-image
    /// pixel coordinates (top-left origin), so a face's prominence is its box area / frame area blended with
    /// how near the box centre sits to the frame centre (500, 500).
    private let isoFrame = CGSize(width: 1000, height: 1000)

    /// A pose-carrying face box at the given pixel rect, so a returned subject can flow into the rest of the
    /// harvest gate (which then reads yaw/pitch). The pose values are immaterial to subject selection — only
    /// the box geometry is.
    private func isoFace(_ rect: CGRect, yaw: Double = 0, pitch: Double = 0) -> FaceBox {
        FaceBox(rect: rect, yaw: yaw, pitch: pitch, roll: 0)
    }

    /// Zero faces -> nil (nothing to enrol this frame).
    func test_subjectFace_zeroFaces_returnsNil() {
        XCTAssertNil(EnrolmentModel.subjectFace(among: [], frameSize: isoFrame))
    }

    /// One face -> that face, trivially the subject. This is the common solo-enrolment path and must behave
    /// exactly as the old exactly-one-face gate did.
    func test_subjectFace_oneFace_isTheSubject() {
        let only = isoFace(CGRect(x: 450, y: 450, width: 100, height: 100))
        XCTAssertEqual(EnrolmentModel.subjectFace(among: [only], frameSize: isoFrame), only,
                       "a single face is always the subject (unchanged solo behaviour)")
    }

    /// Two faces where one is both bigger AND centred clears the strict margin -> that one is the subject.
    /// The subject fills ~16% of the frame dead-centre; the bystander is a small box up in the corner.
    func test_subjectFace_dominantBiggerCentredFace_isSelected() {
        let subject   = isoFace(CGRect(x: 300, y: 300, width: 400, height: 400)) // big, centred
        let bystander = isoFace(CGRect(x: 50,  y: 50,  width: 120, height: 120)) // small, corner
        let chosen = EnrolmentModel.subjectFace(among: [bystander, subject], frameSize: isoFrame)
        XCTAssertEqual(chosen, subject,
                       "a clearly larger, centred face leads the runner-up past the 1.6 margin and is chosen")
    }

    /// Two faces of similar size and position do NOT clear the margin -> nil (fail-closed skip). Side-by-side
    /// equal boxes, symmetric about the centre, have near-equal prominence; neither dominates, so the frame
    /// is skipped rather than guessed.
    func test_subjectFace_twoSimilarFaces_failsClosedToNil() {
        let left  = isoFace(CGRect(x: 250, y: 400, width: 200, height: 200))
        let right = isoFace(CGRect(x: 550, y: 400, width: 200, height: 200))
        XCTAssertNil(EnrolmentModel.subjectFace(among: [left, right], frameSize: isoFrame),
                     "two faces of similar size/position are ambiguous -> skip the frame (fail-closed)")
    }

    /// Documented prominence-blend intent: size is the DOMINANT term. A large off-centre face out-prominences
    /// a small dead-centre face, so the big one wins even though it is further from the frame centre. This
    /// pins the formula's design choice (a framed-up close-up subject banks even when not perfectly centred).
    func test_subjectFace_largeOffCentreBeatsSmallCentred_sizeDominates() {
        let largeOffCentre = isoFace(CGRect(x: 600, y: 600, width: 380, height: 380)) // ~14.4% area, off-centre
        let smallCentred   = isoFace(CGRect(x: 460, y: 460, width: 80,  height: 80))  // ~0.64% area, centred
        // Sanity-check the blend matches the asserted intent before trusting the selector's verdict.
        let pLarge = EnrolmentModel.prominence(of: largeOffCentre, in: isoFrame)
        let pSmall = EnrolmentModel.prominence(of: smallCentred, in: isoFrame)
        XCTAssertGreaterThan(pLarge, pSmall * EnrolmentModel.defaultDominanceMargin,
                             "the size term dominates: the large off-centre face leads past the margin")
        XCTAssertEqual(EnrolmentModel.subjectFace(among: [smallCentred, largeOffCentre], frameSize: isoFrame),
                       largeOffCentre,
                       "size-led prominence picks the large off-centre face over a small centred one")
    }

    /// Centrality is the tie-breaker: two SAME-size boxes, one centred and one in the corner, are NOT a
    /// 1.6x split (size is equal, only the small centrality weight differs), so the frame fails closed. This
    /// guards against the blend ever letting position alone manufacture false dominance between equal sizes.
    func test_subjectFace_equalSizeDifferentPosition_doesNotManufactureDominance() {
        let centred = isoFace(CGRect(x: 400, y: 400, width: 200, height: 200))
        let corner  = isoFace(CGRect(x: 0,   y: 0,   width: 200, height: 200))
        XCTAssertNil(EnrolmentModel.subjectFace(among: [centred, corner], frameSize: isoFrame),
                     "equal-size boxes never reach a 1.6x lead on centrality alone -> fail-closed")
    }

    /// A degenerate (non-positive) frame size cannot normalise the geometry, so the multi-face case fails
    /// closed rather than dividing by zero or guessing.
    func test_subjectFace_degenerateFrameSize_failsClosed() {
        let a = isoFace(CGRect(x: 0, y: 0, width: 100, height: 100))
        let b = isoFace(CGRect(x: 200, y: 200, width: 50, height: 50))
        XCTAssertNil(EnrolmentModel.subjectFace(among: [a, b], frameSize: .zero),
                     "a zero-size frame can't establish dominance -> skip (fail-closed)")
    }

    /// Purity / never-embed-bystanders guarantee (§4.1): `subjectFace` is a pure static function over face
    /// geometry — it takes NO pipeline and CANNOT embed anything. Its only outputs are an element of the input
    /// array (the chosen subject) or nil. We assert the returned subject is one of the supplied boxes, so by
    /// construction no embedding or identity work ran on the non-subject faces — only geometry was read.
    func test_subjectFace_isPureGeometry_returnsAnInputFaceNeverEmbeds() {
        let subject   = isoFace(CGRect(x: 300, y: 300, width: 400, height: 400))
        let bystander = isoFace(CGRect(x: 50,  y: 50,  width: 120, height: 120))
        let input = [bystander, subject]
        let chosen = EnrolmentModel.subjectFace(among: input, frameSize: isoFrame)
        XCTAssertNotNil(chosen)
        XCTAssertTrue(input.contains(chosen!),
                      "the subject is one of the input boxes — selection read geometry only, embedded nothing")
    }

    // MARK: - Identity / naming

    func test_newEnrolment_hasNoExistingIdAndDefaultName() {
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil))
        XCTAssertNil(model.existingID)
        XCTAssertFalse(model.isRecapture)
        XCTAssertTrue(model.name.hasPrefix("Member "), "a new enrolment mints a Member XXXX default")
    }

    func test_recapture_fixesIdAndName() {
        let id = UUID()
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil), existingID: id, name: "Annie")
        XCTAssertEqual(model.existingID, id)
        XCTAssertTrue(model.isRecapture)
        XCTAssertEqual(model.name, "Annie", "recapture keeps the existing person's name")
    }

    func test_recapture_reset_preservesNameNotRandomises() {
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil), existingID: UUID(), name: "Annie")
        model.reset()
        drainMain()
        XCTAssertEqual(model.name, "Annie", "resetting a recapture keeps the fixed name")
    }

    func test_newEnrolment_reset_mintsAFreshDefaultName() {
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil))
        let first = model.name
        model.reset()
        drainMain()
        XCTAssertTrue(model.name.hasPrefix("Member "))
        XCTAssertNotEqual(model.name, first, "a new-enrolment reset rolls a fresh default name")
    }

    // MARK: - Harvest gating (arm guard)

    func test_capture_doesNotBeginUntilStartIsCalled() {
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil))
        XCTAssertFalse(model.hasStarted, "a freshly created model has not begun capture")
    }

    func test_framesBeforeArm_doNotCapture() {
        // Before Start, frames are display-only: no detection, no embed, no slot fill.
        let pipeline = ScriptedPipeline(nextFace: face(for: .straight))
        let model = EnrolmentModel(pipeline: pipeline)
        // Not armed: push several qualifying frames.
        for _ in 0..<5 { pushFrame(model, pipeline, face: face(for: .straight)) }
        drainMain()
        XCTAssertEqual(pipeline.embedCount, 0, "no capture pipeline runs before the model is armed")
        XCTAssertTrue(model.thumbnails.isEmpty, "no slot fills before Start")
    }

    // MARK: - Get-ready countdown (one-time, before harvesting)

    /// Drive main until `cond` holds or the deadline passes, so async countdown ticks land before asserting.
    private func waitUntil(_ timeout: Double = 2.0, _ cond: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !cond() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func test_start_setsCountdownToThreeAndDoesNotArmImmediately() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        model.countdownTickSeconds = 0.2   // long enough to observe the count before it arms
        model.selectCamera(.myself)
        model.start()
        // The count begins at 3 and capture is NOT yet armed.
        waitUntil { model.countdown == 3 }
        XCTAssertEqual(model.countdown, 3, "Start opens the get-ready countdown at 3")
        XCTAssertFalse(model.isCapturing, "Start does NOT arm capture until the countdown completes")
    }

    func test_countdown_doesNotHarvestWhileCounting() {
        // No detection / embed / slot fill may happen while the get-ready count is running — isCapturing is
        // false, so the harvest loop's guard blocks everything. Push a qualifying frame mid-count: nothing fills.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        model.countdownTickSeconds = 0.3
        model.selectCamera(.myself)
        model.start()
        waitUntil { model.countdown != nil }
        XCTAssertNotNil(model.countdown, "a count is running")
        // A qualifying straight frame during the count must fill nothing and run no embed.
        for _ in 0..<5 { pushFrame(model, pipeline, face: face(for: .straight)) }
        drainMain()
        XCTAssertEqual(pipeline.embedCount, 0, "no embedding runs while the get-ready count is showing")
        XCTAssertTrue(model.thumbnails.isEmpty, "no slot fills while the get-ready count is showing")
        XCTAssertNil(model.windowingPose, "no best-of-window opens during the count")
    }

    func test_countdown_armsCaptureWhenItReachesZero() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        model.countdownTickSeconds = tinyTick
        model.selectCamera(.myself)
        model.start()
        waitUntil { model.isCapturing }
        XCTAssertNil(model.countdown, "once the countdown elapses it clears to nil")
        XCTAssertTrue(model.isCapturing, "once the countdown elapses capture is armed")
    }

    func test_stop_duringCountdown_cancelsItAndNeverArms() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        model.countdownTickSeconds = 0.3   // slow enough to interrupt mid-count
        model.selectCamera(.myself)
        model.start()
        waitUntil { model.countdown != nil }
        XCTAssertNotNil(model.countdown, "a count is running")
        model.stop()
        // Wait out well past what a full count would have taken; capture must NEVER arm.
        waitUntil(1.0) { model.countdown == nil }
        XCTAssertNil(model.countdown, "stop cancels the in-flight countdown")
        XCTAssertFalse(model.isCapturing, "stop during the countdown leaves capture disarmed")
        // Belt-and-braces: give the cancelled task ample time, then re-check it never flipped true.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(model.isCapturing, "a cancelled countdown can never arm capture after the fact")
    }

    func test_reset_duringCountdown_cancelsItAndNeverArms() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        model.countdownTickSeconds = 0.3
        model.selectCamera(.myself)
        model.start()
        waitUntil { model.countdown != nil }
        XCTAssertNotNil(model.countdown, "a count is running")
        model.reset()
        waitUntil(1.0) { model.countdown == nil }
        XCTAssertNil(model.countdown, "reset cancels the in-flight countdown")
        XCTAssertFalse(model.isCapturing, "reset during the countdown leaves capture disarmed")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(model.isCapturing, "a reset-cancelled countdown can never arm capture after the fact")
    }

    func test_start_isNoOpWhileAlreadyCounting() {
        // A second Start while a count is already running must not stack a second countdown.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        model.countdownTickSeconds = 0.3
        model.selectCamera(.myself)
        model.start()
        waitUntil { model.countdown == 3 }
        model.start()   // second tap: ignored
        XCTAssertEqual(model.countdown, 3, "a second Start mid-count does not restart the countdown")
        XCTAssertFalse(model.isCapturing)
    }

    func test_start_requiresACameraChoice() {
        // Start with no camera chosen opens no countdown and does not arm.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        model.countdownTickSeconds = tinyTick
        model.start()   // no selectCamera
        drainMain()
        XCTAssertNil(model.countdown, "Start with no camera choice opens no countdown")
        XCTAssertFalse(model.isCapturing, "Start with no camera choice does not arm")
    }

    func test_beginNextPerson_doesNotStartACountdown() {
        // "Next" re-arms instantly: it must NOT open a get-ready countdown, and capture stays armed.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        model.beginNextPerson()
        drainMain()
        XCTAssertNil(model.countdown, "Next does not open a get-ready countdown")
        XCTAssertTrue(model.isCapturing, "Next keeps capture armed without re-counting")
    }

    // MARK: - Harvest fills slots + reaches review

    func test_harvest_qualifyingFramesFillTheMatchingSlot() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        // A best-of-window opens on the first qualifying frame and commits when the clock passes the window.
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertNotNil(model.thumbnails[.straight], "the committed best-of-window fills the straight slot")
        XCTAssertNotNil(model.review(for: .straight), "the filled slot keeps a wider review snapshot")
        XCTAssertNotNil(model.captureScore(for: .straight), "the filled slot stores its composite score")
        XCTAssertGreaterThanOrEqual(model.captureScore(for: .straight) ?? -1,
                                    EnrolmentModel.defaultCaptureThreshold,
                                    "a captured slot's score is at or above the capture threshold")
    }

    /// End-to-end #88 guard at the harvest-loop level: once `.straight` is filled, a stream of NEUTRAL
    /// frontal frames must NOT fill the `.smile` slot (they no longer collapse into the same look), but a
    /// stream of SMILING frontal frames does. Proves the smile gate is live on the real frame path, not just
    /// in the pure predicate.
    func test_harvest_neutralFrontalDoesNotFillSmile_butASmileDoes() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        // Fill straight first (canonical order) so the only remaining frontal slot is smile.
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertNotNil(model.thumbnails[.straight], "straight fills first from a frontal face")

        // A neutral frontal face (smile below threshold) must NOT bank as a smile, no matter how many frames.
        let frontal = CGRect(x: 40, y: 40, width: 100, height: 100)
        let neutral = FaceBox(rect: frontal, yaw: 0, pitch: 0, roll: 0, smile: 0.1)
        for _ in 0..<3 { pushFrame(model, pipeline, face: neutral) }
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: neutral)
        drainMain()
        XCTAssertNil(model.thumbnails[.smile], "a neutral frontal face must NOT fill the smile slot (#88)")

        // Now an actual smile fills it.
        captureSlot(model, clock, pipeline, pose: .smile)   // face(for: .smile) carries smile: 0.9
        XCTAssertNotNil(model.thumbnails[.smile], "a verified smile fills the smile slot")
    }

    /// DIRECTED replacement for the retired diagonal-over-cardinal preference (item C): under direction the
    /// ambiguity it solved cannot occur, because only ONE slot is ever open. When `.downLeft` is the active
    /// target, a combined left-and-down frame (which also clears the cardinal LEFT yaw gate) can ONLY bank as
    /// `.downLeft` — it can never accidentally fill `.left`, because `.left` is not the active target. We drive
    /// the directed sweep to `.downLeft` (the last directed pose), then push the combined frame.
    func test_directed_combinedTurnAndNodBanksAsTheActiveDiagonal_notTheCardinal() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        // Walk every directed pose UP TO (but not including) the final `.downLeft`, so `.downLeft` is the
        // active target and `.left` is already filled — proving the combined frame banks as the diagonal.
        // Re-centre between each pose so the next one is armed (the new per-pose cadence).
        for pose in EnrolmentModel.directedOrder.dropLast() {
            captureSlotThenRecentre(model, clock, pipeline, pose: pose)
        }
        XCTAssertEqual(model.activeTargetPose, .downLeft, "the sweep's last active target is downLeft")
        // face(for: .downLeft) is yaw -0.5 / pitch 0.4 — past BOTH the diagonal gates AND the cardinal LEFT
        // turn threshold. Only `.downLeft` is empty + active, so it is the only slot this can fill.
        captureSlot(model, clock, pipeline, pose: .downLeft)
        XCTAssertNotNil(model.thumbnails[.downLeft], "the combined turn-and-nod frame banks as the active diagonal")
    }

    /// DIRECTED: a cardinal cell still fills from a level profile when IT is the active target — the directed
    /// model never starves a cardinal. When `.left` is the active target, a level left profile (no nod) fills
    /// it; a combined down-left frame would ALSO satisfy the LEFT gate, but here we use a clean level profile.
    func test_directed_cardinalFillsFromALevelProfileWhenItIsTheActiveTarget() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        // `.left` is the 9th directed pose; walk up to it so it is the active target. Re-centre between each
        // pose so the next one is armed (the new per-pose cadence).
        let upToLeft = Array(EnrolmentModel.directedOrder.prefix { $0 != .left })
        for pose in upToLeft { captureSlotThenRecentre(model, clock, pipeline, pose: pose) }
        XCTAssertEqual(model.activeTargetPose, .left, "the active target is now the cardinal left")
        captureSlot(model, clock, pipeline, pose: .left)   // a level left profile (no nod)
        XCTAssertNotNil(model.thumbnails[.left], "a level left profile fills the active cardinal LEFT cell")
    }

    // MARK: - Best-of-window: open, track best, commit once

    func test_window_firstQualifyingFrameOpensWindowButDoesNotFillSlot() {
        // The first qualifying frame (after the >=2 streak) OPENS a window and surfaces the "locking in" cue,
        // but the slot must stay empty and no embedding may run until the window elapses.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, _) = makeModel(pipeline: pipeline)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .straight)) }   // opens the window
        drainMain()
        XCTAssertNil(model.thumbnails[.straight], "an open window does not yet fill the slot")
        XCTAssertEqual(pipeline.embedCount, 0, "no embedding runs while the window is open")
        XCTAssertEqual(model.windowingPose, .straight, "the windowing slot surfaces the locking-in cue")
    }

    func test_window_higherScoreFrameBecomesTheKeptBest() {
        // Within a window, a strictly higher-scoring qualifying frame replaces the best; the committed slot
        // carries that higher score. Bigger face fraction -> higher imageQuality -> higher composite. The
        // live readout mirrors the per-frame composite, so it gives us the opening score to compare against.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        // Open the window with a smaller (lower-scoring) straight face. 60px on a 200px frame is below the
        // scorer's face-fraction saturation point (80px), so its composite is strictly lower — and the
        // 60->80 co-origin boxes overlap at IoU 0.56, over the subject-track gate, so the lock holds.
        for _ in 0..<3 { pushFrame(model, pipeline, face: straightFace(side: 60)) }
        drainMain()
        let openingScore = model.liveScore ?? -1
        // A bigger straight face during the window scores higher and becomes the kept best.
        pushFrame(model, pipeline, face: straightFace(side: 80))
        // Commit and read the stored score.
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: straightFace(side: 80))
        drainMain()
        let committed = model.captureScore(for: .straight) ?? -1
        XCTAssertGreaterThan(committed, openingScore,
                             "a higher-scoring frame within the window becomes the committed best")
    }

    func test_window_lowerScoreFrameDoesNotReplaceBest() {
        // A lower-scoring qualifying frame during the window must NOT replace the best. Open with a big
        // (high-scoring) face, then offer a smaller (lower-scoring) one; the committed score stays the high one.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: straightFace(side: 80)) }    // high best (saturated)
        drainMain()
        let high = model.liveScore ?? -1
        pushFrame(model, pipeline, face: straightFace(side: 60))                       // lower: ignored
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: straightFace(side: 80))
        drainMain()
        let committed = model.captureScore(for: .straight) ?? -1
        XCTAssertEqual(committed, high, accuracy: 1e-9,
                       "a lower-scoring frame within the window does not replace the kept best")
    }

    func test_window_commitsBestAfterWindowElapsesAndEmbedsOnce() {
        // Across an entire window of several qualifying frames, the EXPENSIVE embed runs exactly ONCE — only
        // for the winner at commit — and the commit fires the success haptic + fills the slot.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: straightFace(side: 100)) }   // open
        pushFrame(model, pipeline, face: straightFace(side: 120))                       // a few candidates
        pushFrame(model, pipeline, face: straightFace(side: 140))
        drainMain()
        XCTAssertEqual(pipeline.embedCount, 0, "no embedding during the open window — only the cheap score")
        XCTAssertNil(model.thumbnails[.straight], "slot still empty mid-window")

        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: straightFace(side: 140))   // trips the elapsed check -> commit
        drainMain()
        XCTAssertEqual(pipeline.embedCount, 1, "embedding runs exactly once — for the winning frame at commit")
        XCTAssertNotNil(model.thumbnails[.straight], "the committed best fills the slot")
        XCTAssertNil(model.windowingPose, "the locking-in cue clears once the window commits")
    }

    func test_window_clearedOnStop() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, _) = makeModel(pipeline: pipeline)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .straight)) }   // open a window
        drainMain()
        XCTAssertEqual(model.windowingPose, .straight)
        model.stop()
        drainMain()
        XCTAssertNil(model.windowingPose, "stop clears the open best-of-window (and its in-flight best frame)")
    }

    func test_window_clearedOnReset() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, _) = makeModel(pipeline: pipeline)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .straight)) }
        drainMain()
        XCTAssertEqual(model.windowingPose, .straight)
        model.reset()
        drainMain()
        XCTAssertNil(model.windowingPose, "reset clears the open best-of-window")
    }

    func test_window_clearedOnRecapture() {
        // A recapture must abandon any open window for the prior look and pulse the redone slot instead.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        // Re-enter harvest-like windowing is not possible from review, so recapture directly: it must clear
        // any window state and set up the redone slot cleanly.
        model.recapture(.left)
        drainMain()
        XCTAssertNil(model.windowingPose, "recapture leaves no stale window pose")
        // Open a window for the redone look, then recapture again to prove the open window is dropped.
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .left)) }
        drainMain()
        XCTAssertEqual(model.windowingPose, .left, "a window opens for the redone look")
        model.recapture(.right)
        drainMain()
        XCTAssertNil(model.windowingPose, "recapturing a different look clears the prior open window")
    }

    func test_harvest_singleFlukeFrameDoesNotFillASlot() {
        // The light stability streak (>= 2) means one lone qualifying frame must not even OPEN a window, so
        // advancing the clock has nothing to commit.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))   // exactly one: no window opens
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: face(for: .straight))   // elapsed check finds no window
        drainMain()
        XCTAssertNil(model.thumbnails[.straight], "one fluke qualifying frame does not open/commit a window")
    }

    func test_harvest_allLooksReachReviewAndMakeAFinishedPerson() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        let n = EnrolmentModel.allPoses.count
        XCTAssertEqual(model.thumbnails.count, n, "every grid cell fills")
        XCTAssertEqual(model.phase, .review, "filling every cell enters review")
        let finished = model.finishedPerson()
        XCTAssertNotNil(finished, "a fully filled grid makes a finished person")
        XCTAssertEqual(finished?.captures.count, n)
    }

    func test_harvest_noClearFace_doesNotCapture() {
        let pipeline = ScriptedPipeline(nextFace: nil)   // no face this frame
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        for _ in 0..<5 { pushFrame(model, pipeline, face: nil) }
        drainMain()
        XCTAssertEqual(pipeline.embedCount, 0, "no clear face -> no embed, no capture")
        XCTAssertTrue(model.thumbnails.isEmpty, "no clear face -> no slot fills")
    }

    func test_harvest_twoFaces_doNotCapture() {
        let two = ScriptedTwoFacePipeline()
        let model = EnrolmentModel(pipeline: two)
        arm(model)
        for _ in 0..<5 { model.cameraSession(model.camera, didOutput: qualityFrame()) }
        drainMain()
        XCTAssertEqual(two.embedCount, 0, "two detected faces is ambiguous — the harvest never captures")
        XCTAssertTrue(model.thumbnails.isEmpty, "two faces -> no slot fills")
    }

    func test_harvest_softFrameBelowThreshold_doesNotCapture() {
        // A blank (zero high-frequency, dark) frame with a tiny face scores below the composite threshold,
        // so even with the correct pose the slot must NOT fill (no garbage capture to force progress).
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        // A small, dark, featureless frame: low luminance + tiny face fraction -> imageQuality near 0.
        let tinyFace = FaceBox(rect: CGRect(x: 2, y: 2, width: 6, height: 6), yaw: 0, pitch: 0, roll: 0)
        for _ in 0..<5 {
            pipeline.nextFace = tinyFace
            model.cameraSession(model.camera, didOutput: darkFrame())
        }
        drainMain()
        XCTAssertEqual(pipeline.embedCount, 0, "a sub-threshold (soft/tiny) frame is skipped, never captured")
        XCTAssertNil(model.thumbnails[.straight], "no slot fills from a sub-threshold frame")
    }

    // MARK: - Best-of-window seed-vs-best instrumentation (dev display state)

    func test_windowStat_recordsSeedOnOpenAndImprovesWhenBetterFrameArrives() {
        // A higher-scoring frame within the window must lift the committed WindowStat above its seed:
        // best > seed and improved == true. Open with a smaller (lower-scoring) straight face, then feed a
        // bigger (higher-scoring) one before the window elapses.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: straightFace(side: 60)) }   // open: seed = small
        drainMain()
        pushFrame(model, pipeline, face: straightFace(side: 80))                       // better: new best
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: straightFace(side: 80))                       // commit
        drainMain()

        let stat = model.windowStat(for: .straight)
        XCTAssertNotNil(stat, "a committed window records its seed-vs-best stat")
        XCTAssertGreaterThan(stat?.best ?? -1, stat?.seed ?? 1,
                             "a better frame within the window lifts best above the seed")
        XCTAssertTrue(stat?.improved ?? false, "best > seed reads as improved")
        XCTAssertGreaterThan(stat?.uplift ?? -1, 0, "uplift is the positive best - seed delta")
        XCTAssertGreaterThanOrEqual(stat?.improvementCount ?? 0, 1,
                                    "at least one strict improvement is counted")
    }

    func test_windowStat_noBetterFrameLeavesBestEqualToSeed() {
        // When no frame beats the opener, the committed WindowStat has best == seed, improved == false,
        // zero uplift, and zero improvements. Open with a big (saturated) face, then only feed equal/lower
        // frames; nothing replaces the best.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: straightFace(side: 80)) }   // seed = high best
        pushFrame(model, pipeline, face: straightFace(side: 60))                       // lower: ignored
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: straightFace(side: 80))                       // commit
        drainMain()

        let stat = model.windowStat(for: .straight)
        XCTAssertNotNil(stat, "a committed window records its seed-vs-best stat even with no improvement")
        XCTAssertEqual(stat?.best ?? -1, stat?.seed ?? -2, accuracy: 1e-9,
                       "with no better frame, best equals the seed")
        XCTAssertFalse(stat?.improved ?? true, "best == seed reads as not improved")
        XCTAssertEqual(stat?.uplift ?? -1, 0, accuracy: 1e-9, "no uplift when best equals seed")
        XCTAssertEqual(stat?.improvementCount ?? -1, 0, "no strict improvements counted")
    }

    func test_windowStats_clearedOnStop() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertNotNil(model.windowStat(for: .straight), "a committed window leaves a stat")
        model.stop()
        drainMain()
        XCTAssertNil(model.windowStat(for: .straight), "stop zeroes the dev window stats")
    }

    func test_windowStats_clearedOnReset() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertNotNil(model.windowStat(for: .straight))
        model.reset()
        drainMain()
        XCTAssertNil(model.windowStat(for: .straight), "reset zeroes the dev window stats")
    }

    func test_windowStats_clearedForOneSlotOnRecapture() {
        // Recapture drops just the redone slot's stat (the other five stand) until that look refills.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        XCTAssertNotNil(model.windowStat(for: .left), "every filled slot has a window stat")
        XCTAssertNotNil(model.windowStat(for: .straight))

        model.recapture(.left)
        drainMain()
        XCTAssertNil(model.windowStat(for: .left), "recapture clears the redone slot's stat")
        XCTAssertNotNil(model.windowStat(for: .straight), "the other slots' stats are untouched")
    }

    func test_windowStats_clearedOnZeroAllSnapshots() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        XCTAssertNotNil(model.windowStat(for: .straight))
        model.zeroAllSnapshots()
        drainMain()
        XCTAssertNil(model.windowStat(for: .straight), "zeroAllSnapshots clears the dev window stats")
    }

    func test_windowStats_clearedOnBeginNextPerson() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        XCTAssertNotNil(model.windowStat(for: .straight))
        model.beginNextPerson()
        drainMain()
        XCTAssertNil(model.windowStat(for: .straight), "Next zeroes the dev window stats for the fresh person")
    }

    // MARK: - Targeted recapture

    func test_recapture_dropsOneSlotAndRefillsOnlyThatOne() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        XCTAssertEqual(model.phase, .review)

        model.recapture(.left)
        drainMain()
        XCTAssertNil(model.thumbnails[.left], "recapture clears the redone slot")
        XCTAssertNotNil(model.thumbnails[.straight], "the other five slots are untouched")
        XCTAssertEqual(model.phase, .recapturing(.left), "recapture hunts for only the redone look")

        // A non-matching look during recapture must NOT open/commit a window (only the redone look is wanted).
        pushFrame(model, pipeline, face: face(for: .right))
        pushFrame(model, pipeline, face: face(for: .right))
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: face(for: .right))
        drainMain()
        XCTAssertNil(model.thumbnails[.left], "a non-matching look does not refill the redone slot")
        XCTAssertEqual(model.phase, .recapturing(.left), "still hunting the redone look")

        // The redone look refills the slot (best-of-window commit) and returns to review.
        captureSlot(model, clock, pipeline, pose: .left)
        XCTAssertNotNil(model.thumbnails[.left], "the redone look refills its slot")
        XCTAssertEqual(model.phase, .review, "a completed recapture returns to review")
    }

    // MARK: - Live capture threshold + score readout (dev tooling)

    func test_liveCaptureThreshold_aboveOne_blocksAllCaptures() {
        // The harvest loop reads the live threshold each frame. A threshold above the max possible score
        // (the composite is 0...1) must block every slot fill, even for otherwise-qualifying frames.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        model.setCaptureThreshold(1.01)
        arm(model)
        for _ in 0..<5 { pushFrame(model, pipeline, face: face(for: .straight)) }
        drainMain()
        XCTAssertNil(model.thumbnails[.straight],
                     "a live threshold above 1.0 blocks capture of an otherwise-qualifying frame")
    }

    func test_liveCaptureThreshold_loweringMidStream_takesEffectWithoutReArming() {
        // Start with a blocking threshold, push qualifying frames (no window opens), then lower the threshold
        // live WITHOUT re-arming and run a best-of-window: the slot now fills, proving the camera-queue loop
        // reads the live value each frame rather than a value snapshotted at arm time.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        model.setCaptureThreshold(1.01)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .straight)) }
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        XCTAssertNil(model.thumbnails[.straight], "high threshold opens no window, so nothing commits")

        model.setCaptureThreshold(0.0)   // live lower; no re-arm
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertNotNil(model.thumbnails[.straight],
                        "lowering the live threshold mid-stream fills the slot without re-arming")
    }

    func test_liveScore_publishesForAMatchingPoseFrame() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        XCTAssertNotNil(model.liveScore, "a frame matching a needed slot publishes a live score")
        XCTAssertGreaterThan(model.liveScore ?? -1, 0, "the published live score is the 0...1 composite")
    }

    func test_liveScore_clearedWhenNoFacePresent() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))   // publishes a score
        drainMain()
        XCTAssertNotNil(model.liveScore)
        pushFrame(model, pipeline, face: nil)   // no face -> readout clears
        drainMain()
        XCTAssertNil(model.liveScore, "the live score clears to nil when no usable face is present")
    }

    // MARK: - Stable id + currentPerson (auto-save commit path)

    func test_personID_newEnrolmentIsStableAcrossCommits() {
        // A new enrolment mints one stable id and reuses it for every commit, so repeated saves upsert a
        // single roster record. The id is independent of the captured set and the name.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        let id = model.personID
        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertEqual(model.personID, id, "the new-person id is stable as slots fill")
        XCTAssertEqual(model.currentPerson()?.id, id, "the committed person carries the stable id")
    }

    func test_personID_recaptureUsesExistingId() {
        let existing = UUID()
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil), existingID: existing, name: "Annie")
        XCTAssertEqual(model.personID, existing, "recapture's personID is the existing person's id")
    }

    func test_currentPerson_partialIsSavable() {
        // PARTIALS are saved for a new enrolment: a single captured slot yields a savable person (the
        // bug fix — leaving must save whatever was captured, not discard it).
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertEqual(model.thumbnails.count, 1, "exactly one slot filled (a partial)")
        let person = model.currentPerson()
        XCTAssertNotNil(person, "a partial (>= 1 capture) is savable via currentPerson")
        XCTAssertEqual(person?.captures.count, 1, "currentPerson carries the captured-so-far set")
    }

    func test_currentPerson_zeroCapturesIsNotSavable() {
        let model = EnrolmentModel(pipeline: ScriptedPipeline(nextFace: nil))
        XCTAssertNil(model.currentPerson(), "a zero-capture person is never saved")
    }

    func test_currentPerson_blankNameIsNotSavable() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)
        model.name = "   "
        XCTAssertNil(model.currentPerson(), "a blank name yields no savable person even with captures")
    }

    func test_currentPerson_completeSetCarriesEveryCellOrdered() {
        // The completeness path via currentPerson: every cell filled -> one capture per cell in canonical
        // pose order (straight first ... smile last).
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        let person = model.currentPerson()
        XCTAssertEqual(person?.captures.count, EnrolmentModel.allPoses.count,
                       "a complete set is savable via currentPerson")
        XCTAssertEqual(person?.captures.map(\.pose),
                       EnrolmentModel.allPoses.map(\.name),
                       "captures are in canonical pose order")
    }

    // MARK: - beginNextPerson (Next: keep armed, fresh id, cleared slots)

    func test_beginNextPerson_keepsArmedClearsSlotsAndMintsNewId() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        XCTAssertEqual(model.thumbnails.count, EnrolmentModel.allPoses.count)
        let firstID = model.personID
        let firstName = model.name

        model.beginNextPerson()
        drainMain()

        XCTAssertTrue(model.isCapturing, "Next keeps capture ARMED (no re-Start needed)")
        XCTAssertTrue(model.thumbnails.isEmpty, "Next clears all slots for the fresh person")
        XCTAssertNil(model.review(for: .straight), "Next zeroes the in-memory review snapshots")
        XCTAssertEqual(model.phase, .harvesting, "Next returns to harvesting")
        XCTAssertNotEqual(model.personID, firstID, "Next mints a NEW stable id (its own record)")
        XCTAssertTrue(model.name.hasPrefix("Member "), "Next sets a fresh default name")
        XCTAssertNotEqual(model.name, firstName, "the fresh default name differs from the saved person's")
    }

    func test_beginNextPerson_thenHarvestFillsTheNewPersonsSlots() {
        // After Next, the still-armed harvest loop fills the fresh person's slots without any re-arm.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        model.beginNextPerson()
        drainMain()
        // No arm() call here — capture must already be live.
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertNotNil(model.thumbnails[.straight],
                        "the next person's slots fill from the still-armed loop, no re-Start")
    }

    // MARK: - Confirm / finished person

    func test_finishedPerson_recaptureReusesExistingId() {
        let id = UUID()
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: id, name: "Annie")
        let clock = TestClock()
        model.now = clock.read
        fillAllSlots(model, clock, pipeline)
        let finished = model.finishedPerson()
        XCTAssertEqual(finished?.id, id, "recapture's finished person keeps the original id")
        XCTAssertEqual(finished?.name, "Annie")
        XCTAssertEqual(finished?.captures.count, EnrolmentModel.allPoses.count)
    }

    func test_finishedPerson_nilWhenIncomplete() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertEqual(model.thumbnails.count, 1)
        XCTAssertNil(model.finishedPerson(), "one filled slot is not a finished person")
    }

    func test_finishedPerson_nilWhenNameBlank() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        model.name = "   "
        XCTAssertNil(model.finishedPerson(), "a blank name yields no finished person")
    }

    // MARK: - ADR-0004 in-memory zeroing

    func test_zeroAllSnapshots_clearsThumbnailsAndReviews() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        XCTAssertFalse(model.thumbnails.isEmpty)
        model.zeroAllSnapshots()
        drainMain()
        XCTAssertTrue(model.thumbnails.isEmpty, "ADR-0004: zeroAllSnapshots clears the thumbnails")
        XCTAssertNil(model.review(for: .straight), "ADR-0004: the wider review snapshots are zeroed too")
    }

    func test_reset_zeroesSnapshotsAndDisarms() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        model.reset()
        drainMain()
        XCTAssertTrue(model.thumbnails.isEmpty, "reset zeroes the slots")
        XCTAssertEqual(model.phase, .harvesting, "reset returns to harvesting")
        XCTAssertFalse(model.isCapturing, "reset disarms capture (a fresh person re-arms via Start)")
    }

    func test_stop_zeroesSnapshots() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        model.stop()
        drainMain()
        XCTAssertTrue(model.thumbnails.isEmpty, "ADR-0004: leaving (stop) zeroes any un-confirmed slots")
        XCTAssertNil(model.review(for: .down), "ADR-0004: the wider review snapshots are zeroed on stop")
    }

    // MARK: - Eyewear variants (glasses-aware enrolment, Refs #92)

    func test_baseSet_capturesAreUntaggedBaseAndIsRecordingBaseSetIsTrue() {
        // The mandatory first pass records the no-glasses base set: captures carry no variant tag, and the
        // model reports it's recording the base set (so the view can show the loud up-front instruction).
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        XCTAssertTrue(model.isRecordingBaseSet, "the first pass is the base set")
        XCTAssertNil(model.activeVariant, "the base set has no active variant")
        captureSlot(model, clock, pipeline, pose: .straight)
        let person = model.currentPerson()
        XCTAssertEqual(person?.captures.first?.variant, nil, "base-set captures are untagged (the base set)")
        XCTAssertTrue(person?.captures.allSatisfy { $0.isBase } ?? false, "every base capture is a base capture")
    }

    func test_beginVariant_tagsThePassAndAppendsToBaseWithoutReplacingIt() {
        // After the base set, a named variant pass tags its six captures and APPENDS them to the base set —
        // the base captures survive untouched (recall is additive, never a replacement).
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        let n = EnrolmentModel.allPoses.count
        fillAllSlots(model, clock, pipeline)   // base set: n captures, now at review
        XCTAssertEqual(model.currentPerson()?.captures.count, n, "base set is one capture per cell")

        model.beginVariant(named: "reading glasses")
        drainMain()
        XCTAssertEqual(model.activeVariant, "reading glasses", "the variant pass is now active")
        XCTAssertTrue(model.thumbnails.isEmpty, "the variant pass starts with empty slots")
        XCTAssertTrue(model.isCapturing, "the variant pass keeps capture armed (no re-Start)")

        // Fill the variant pass's looks (every cell again).
        for pose in EnrolmentModel.directedOrder { captureSlot(model, clock, pipeline, pose: pose) }
        drainMain()

        let person = model.finishedPerson()
        XCTAssertEqual(person?.captures.count, 2 * n, "base (n) + reading-glasses variant (n) = 2n captures")
        let base = person?.captures.filter { $0.isBase } ?? []
        let variant = person?.captures.filter { $0.variant == "reading glasses" } ?? []
        XCTAssertEqual(base.count, n, "the base captures survive the variant pass")
        XCTAssertEqual(variant.count, n, "the variant pass adds one tagged capture per cell")
        XCTAssertEqual(person?.eyewearVariants, ["reading glasses"], "the recorded variant is listed")
    }

    func test_multipleVariants_eachAppendsItsOwnTaggedSet() {
        // Carl's ask: reading glasses AND sunglasses are separate variants. Two variant passes append two
        // distinct tagged sets on top of the base.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        let n = EnrolmentModel.allPoses.count
        fillAllSlots(model, clock, pipeline)   // base

        model.beginVariant(named: "reading glasses")
        drainMain()
        for pose in EnrolmentModel.directedOrder { captureSlot(model, clock, pipeline, pose: pose) }
        drainMain()

        model.beginVariant(named: "sunglasses")
        drainMain()
        XCTAssertEqual(model.completedVariants, ["reading glasses"],
                       "starting the second variant banks the first into the recorded list")
        for pose in EnrolmentModel.directedOrder { captureSlot(model, clock, pipeline, pose: pose) }
        drainMain()

        let person = model.finishedPerson()
        XCTAssertEqual(person?.captures.count, 3 * n, "base + 2 variants = 3n captures")
        XCTAssertEqual(person?.eyewearVariants, ["reading glasses", "sunglasses"],
                       "both named variants are recorded, in order")
        XCTAssertEqual(person?.captures.filter { $0.variant == "sunglasses" }.count, n)
    }

    func test_beginVariant_eyesCoveredPass_stampsOccludesEyesOnItsCaptures() {
        // Spec §13 (the sunglasses trust tier): a variant pass marked eyes-covered stamps occludesEyes=true
        // on every capture it commits, while the base set stays occludesEyes=false. The bit travels onto the
        // QualityCaptures so the matcher can hold those templates to the stricter bar.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)   // base set: 6 captures, eyes visible

        model.beginVariant(named: "sunglasses", occludesEyes: true)
        drainMain()
        for pose in EnrolmentModel.directedOrder { captureSlot(model, clock, pipeline, pose: pose) }
        drainMain()

        let person = model.finishedPerson()
        let base = person?.captures.filter { $0.isBase } ?? []
        let sunnies = person?.captures.filter { $0.variant == "sunglasses" } ?? []
        XCTAssertEqual(base.count, EnrolmentModel.allPoses.count, "the base captures survive the variant pass")
        XCTAssertEqual(sunnies.count, EnrolmentModel.allPoses.count, "the sunglasses pass adds one tagged capture per grid cell")
        XCTAssertTrue(base.allSatisfy { !$0.occludesEyes }, "the base set never occludes the eyes")
        XCTAssertTrue(sunnies.allSatisfy { $0.occludesEyes },
                      "an eyes-covered variant pass stamps occludesEyes=true on each capture")
    }

    func test_beginVariant_eyesVisiblePass_leavesOccludesEyesFalse() {
        // A named variant whose eyes are still visible (reading/clear glasses) must NOT set the bit, so the
        // tier only tightens recognition for genuinely eye-occluding eyewear. occludesEyes defaults to false.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)

        model.beginVariant(named: "reading glasses")   // occludesEyes defaults to false
        drainMain()
        for pose in EnrolmentModel.directedOrder { captureSlot(model, clock, pipeline, pose: pose) }
        drainMain()

        let person = model.finishedPerson()
        let reading = person?.captures.filter { $0.variant == "reading glasses" } ?? []
        XCTAssertEqual(reading.count, EnrolmentModel.allPoses.count, "the reading-glasses pass adds one tagged capture per grid cell")
        XCTAssertTrue(reading.allSatisfy { !$0.occludesEyes },
                      "an eyes-visible variant leaves occludesEyes false (normal bar)")
    }

    func test_beginVariant_rejectsBlankAndDuplicateNames() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)

        model.beginVariant(named: "   ")
        drainMain()
        XCTAssertNil(model.activeVariant, "a blank variant name is rejected (no pass starts)")
        XCTAssertEqual(model.phase, .review, "a rejected variant leaves the review screen in place")

        model.beginVariant(named: "Reading glasses")
        drainMain()
        for pose in EnrolmentModel.directedOrder { captureSlot(model, clock, pipeline, pose: pose) }
        drainMain()
        XCTAssertTrue(model.isVariantNameTaken("reading glasses"),
                      "the in-progress variant is reported as taken (case-insensitive)")
        // A duplicate (case-insensitive) of the active variant is a no-op: it must not bank the current pass
        // or start a new one — the active pass stays exactly as it was.
        let before = model.currentPerson()?.captures.count
        model.beginVariant(named: "reading GLASSES")
        drainMain()
        XCTAssertEqual(model.activeVariant, "Reading glasses",
                       "a duplicate variant name does not start a new pass (the active one is unchanged)")
        XCTAssertEqual(model.currentPerson()?.captures.count, before,
                       "a rejected duplicate does not bank or drop any captures")
    }

    func test_reset_clearsBankedVariantsAndReturnsToBaseSet() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        model.beginVariant(named: "sunglasses")
        drainMain()
        captureSlot(model, clock, pipeline, pose: .straight)

        model.reset()
        drainMain()
        XCTAssertNil(model.activeVariant, "reset returns to the base set")
        XCTAssertTrue(model.completedVariants.isEmpty, "reset drops the recorded variants")
        XCTAssertTrue(model.isRecordingBaseSet, "reset is back to recording the base set")
        XCTAssertNil(model.currentPerson(), "reset drops every banked + current capture")
    }

    func test_beginNextPerson_clearsBankedVariantsForTheFreshPerson() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        model.beginVariant(named: "reading glasses")
        drainMain()
        for pose in EnrolmentModel.directedOrder { captureSlot(model, clock, pipeline, pose: pose) }
        drainMain()

        model.beginNextPerson()
        drainMain()
        XCTAssertNil(model.activeVariant, "the next person starts on the base set")
        XCTAssertTrue(model.completedVariants.isEmpty, "the next person inherits no recorded variants")
        XCTAssertTrue(model.isRecordingBaseSet, "the next person records the base set first")
    }

    // MARK: - Subject lock (spec §10 capture-trigger contract; PROTOCOL §4.1)

    /// Lock acquisition at arm: the FIRST clear face over the floor becomes the locked subject, and from
    /// then on only geometric continuity (IoU against the track) admits a face. A second clear,
    /// straight-pose face standing elsewhere in frame (zero overlap with the track) is never the subject:
    /// it opens no window and banks nothing, no matter how long it persists within the grace.
    func test_subjectLock_acquiresAtArm_nonOverlappingFaceNeverBanks() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        let subject = FaceBox(rect: CGRect(x: 40, y: 40, width: 100, height: 100), yaw: 0, pitch: 0, roll: 0)
        pushFrame(model, pipeline, face: subject)   // the first clear face over the floor LOCKS
        // A clear face elsewhere in frame — over the floor, perfect straight pose, but ZERO track overlap.
        let elsewhere = FaceBox(rect: CGRect(x: 150, y: 150, width: 45, height: 45), yaw: 0, pitch: 0, roll: 0)
        for _ in 0..<4 { pushFrame(model, pipeline, face: elsewhere) }
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: elsewhere)
        drainMain()
        XCTAssertTrue(model.thumbnails.isEmpty, "a non-overlapping face is not the subject: nothing banks")
        XCTAssertNil(model.windowingPose, "no window ever opens for a non-subject face")
        XCTAssertEqual(pipeline.embedCount, 0, "a non-subject face is never embedded (geometry only)")
    }

    /// Mid-window subject swap: the subject ducks out and a different clear face (now the frame's most
    /// prominent) stands elsewhere while a best-of-window is open. Lock loss -> the window is CANCELLED:
    /// discarded, nothing committed, no embedding ever runs.
    func test_subjectLock_midWindowSwap_cancelsWindowAndBanksNothing() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .straight)) }   // opens the window
        drainMain()
        XCTAssertEqual(model.windowingPose, .straight, "a window is open for the locked subject")

        let intruder = FaceBox(rect: CGRect(x: 145, y: 145, width: 50, height: 50), yaw: 0, pitch: 0, roll: 0)
        pushFrame(model, pipeline, face: intruder)   // clear winner this frame, zero overlap with the track
        drainMain()
        XCTAssertNil(model.windowingPose, "lock loss CANCELS the open best-of-window")

        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: intruder)   // the elapsed check must find nothing to commit
        drainMain()
        XCTAssertNil(model.thumbnails[.straight], "a cancelled window banks NOTHING")
        XCTAssertEqual(pipeline.embedCount, 0, "no embedding runs for a cancelled window")
    }

    /// Grace re-attach: the track survives a brief detection dropout, and within the grace a face
    /// overlapping the last track box re-attaches INSTANTLY — captures resume with no sustained streak.
    func test_subjectLock_graceReattach_capturesWithoutSustainedStreak() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))   // locks
        pushFrame(model, pipeline, face: nil)                    // dropout: the track survives
        drainMain()
        XCTAssertFalse(model.subjectLockLost, "a dropout within grace is not a published lost state")

        clock.advance(by: 1.0)   // still inside the 1.5s grace
        captureSlot(model, clock, pipeline, pose: .straight)     // 3 frames + commit — no 6-frame streak
        XCTAssertNotNil(model.thumbnails[.straight],
                        "within grace the overlapping subject re-attaches instantly and captures resume")
    }

    /// Post-grace re-acquisition: once the grace lapses the track is dead — even a perfectly OVERLAPPING
    /// face must re-earn the lock with a sustained clear streak (6 consecutive clear frames). Until the
    /// streak completes the trigger is silent and the lost state is published for the guidance line.
    func test_subjectLock_postGraceReacquisition_needsSustainedStreak() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))   // locks
        clock.advance(by: EnrolmentModel.subjectTrackGraceSeconds + 0.1)   // the grace lapses

        // Re-acquisition frames 1-5: short of the 6-frame streak — silent, no window, nothing banks.
        for _ in 0..<4 { pushFrame(model, pipeline, face: face(for: .straight)) }
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        XCTAssertNil(model.windowingPose, "no window opens before the sustained streak completes")
        XCTAssertNil(model.thumbnails[.straight], "nothing banks before the sustained streak completes")
        XCTAssertEqual(pipeline.embedCount, 0)
        XCTAssertTrue(model.subjectLockLost, "the lost lock is published for the guidance line")

        // Frame 6 completes the streak: the face is the NEW locked subject; harvesting captures again.
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        XCTAssertFalse(model.subjectLockLost, "re-acquisition clears the published lost state")
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertNotNil(model.thumbnails[.straight], "after re-acquisition the harvest captures again")
    }

    /// Commit-time lock check: if the feed stalls past the grace while a window is open, the elapsed
    /// window must be DISCARDED when frames resume — the stored best is stale (anyone could be standing
    /// in that box now), so committing it would violate the capture-trigger contract.
    func test_subjectLock_stalledFeed_discardsElapsedWindowInsteadOfCommitting() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .straight)) }   // opens the window
        drainMain()
        XCTAssertEqual(model.windowingPose, .straight)

        clock.advance(by: EnrolmentModel.subjectTrackGraceSeconds + 0.2)   // stall: grace AND window elapse
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        XCTAssertNil(model.windowingPose, "the stale window is discarded when the feed resumes")
        XCTAssertNil(model.thumbnails[.straight], "a stale lock at commit time means NO commit")
        XCTAssertEqual(pipeline.embedCount, 0, "the discarded window never embeds")
    }

    // MARK: - Dominance floor (spec §10 rule 3)

    /// A face under the floor is not a subject candidate AT ALL: no lock, no streak, no window — and no
    /// live score either (it is structurally ineligible, not merely soft). 20px on the 200px frame is 0.10
    /// of the frame height, under the 0.12 floor.
    func test_dominanceFloor_subFloorFaceOpensNothing() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        let subFloor = FaceBox(rect: CGRect(x: 90, y: 90, width: 20, height: 20), yaw: 0, pitch: 0, roll: 0)
        for _ in 0..<5 { pushFrame(model, pipeline, face: subFloor) }
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: subFloor)
        drainMain()
        XCTAssertTrue(model.thumbnails.isEmpty, "a sub-floor face fills nothing")
        XCTAssertNil(model.windowingPose, "a sub-floor face opens no window")
        XCTAssertEqual(pipeline.embedCount, 0, "a sub-floor face is never embedded")
        XCTAssertNil(model.liveScore, "a sub-floor face is never even scored (floor gates before scoring)")
        XCTAssertFalse(model.subjectLockLost, "never-locked is not 'lost' — no guidance into an empty room")
    }

    /// The floor predicate honours the dial exactly: at the floor is eligible (>=), just under is not.
    func test_dominanceFloor_boundaryHonoursTheDial() {
        let frame = CGSize(width: 1000, height: 1000)
        let floorPx = EnrolmentModel.dominanceFloor * 1000
        let atFloor = isoFace(CGRect(x: 0, y: 0, width: floorPx, height: floorPx))
        let below   = isoFace(CGRect(x: 0, y: 0, width: floorPx - 1, height: floorPx - 1))
        XCTAssertTrue(EnrolmentModel.clearsDominanceFloor(atFloor, frameSize: frame),
                      "exactly at the floor is eligible (>=)")
        XCTAssertFalse(EnrolmentModel.clearsDominanceFloor(below, frameSize: frame),
                       "just under the floor is structurally ineligible")
    }

    /// Review finding 19: `0 >= margin * 0` is TRUE, so without the explicit positive-prominence guard a
    /// frame of degenerate zero-area boxes would elect a "subject". It must fail closed to nil instead.
    func test_subjectFace_zeroProminence_failsClosed() {
        let a = isoFace(CGRect(x: 100, y: 100, width: 0, height: 0))
        let b = isoFace(CGRect(x: 600, y: 600, width: 0, height: 0))
        XCTAssertNil(EnrolmentModel.subjectFace(among: [a, b], frameSize: isoFrame),
                     "two zero-prominence faces can never establish dominance (fail-closed)")
    }

    // MARK: - Recapture guards (review finding 10)

    /// A stray tap on a filled constellation cell MID-HARVEST is a NO-OP: the slot keeps its capture and
    /// snapshot, the phase stays harvesting, and the sweep continues — it can no longer abort the sweep
    /// and auto-commit a partial person.
    func test_recapture_isNoOpMidHarvest() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)   // 1 of 10 filled: mid-harvest

        model.recapture(.straight)
        drainMain()
        XCTAssertEqual(model.phase, .harvesting, "a mid-harvest tap on a filled cell is a NO-OP")
        XCTAssertNotNil(model.thumbnails[.straight], "the no-op does not clear the slot")
        XCTAssertNotNil(model.review(for: .straight), "the slot's review snapshot stands")

        // The sweep continues unharmed: the NEXT directed look banks and we are still NOT bounced into review.
        // Under direction the next look is the active target (smile, after straight), not an arbitrary slot.
        let nextTarget = model.activeTargetPose ?? .smile
        captureSlot(model, clock, pipeline, pose: nextTarget)
        XCTAssertEqual(model.phase, .harvesting, "no auto-jump to review over a half-filled grid")
        XCTAssertNotNil(model.thumbnails[nextTarget])
    }

    /// A recapture's commit returns to WHERE IT CAME FROM. Retargeting an in-flight redo (tapping a second
    /// filled cell while already recapturing) means the new redo did NOT come from review — so its commit
    /// RESUMES HARVESTING while cells remain, and review only returns once the grid is complete again.
    /// (The plain from-review redo returning to review is covered by
    /// `test_recapture_dropsOneSlotAndRefillsOnlyThatOne`.)
    func test_recapture_retargetedRedoResumesHarvestingThenReviewWhenComplete() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        XCTAssertEqual(model.phase, .review)

        model.recapture(.left)    // from review
        drainMain()
        model.recapture(.right)   // retarget mid-redo: this one came from the redo, not review
        drainMain()
        XCTAssertEqual(model.phase, .recapturing(.right))
        XCTAssertNil(model.thumbnails[.left])
        XCTAssertNil(model.thumbnails[.right])

        captureSlot(model, clock, pipeline, pose: .right)
        XCTAssertEqual(model.phase, .harvesting,
                       "cells remain (.left): the commit RESUMES harvesting instead of forcing review")
        captureSlot(model, clock, pipeline, pose: .left)
        XCTAssertEqual(model.phase, .review, "the grid is complete again -> review")
        XCTAssertNotNil(model.finishedPerson(), "the re-completed grid makes a finished person")
    }

    // MARK: - Scoped recapture preserves corrections (review finding 8)

    /// Corrections always carry variant=nil, so the old `$0.variant != variant` survival rule silently
    /// destroyed every deliberate correction on a bare-set recapture. The rule is now "different set OR a
    /// correction": the scoped set's SWEEP captures are replaced; corrections always survive (and then
    /// compete per-cell as normal).
    func test_scopeRecapture_keepsCorrectionsAndReplacesScopedSweep() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: UUID(), name: "Annie")
        model.countdownTickSeconds = tinyTick
        let clock = TestClock()
        model.now = clock.read

        func capture(pose: String, variant: String?, isCorrection: Bool = false) -> QualityCapture {
            var v = [Float](repeating: 0, count: 512); v[0] = 1
            return QualityCapture(pose: pose, embedding: try! Embedding(values: v), score: 0.9, yaw: 0, pitch: 0,
                                  variant: variant, occludesEyes: false, isCorrection: isCorrection)
        }
        let existing = [
            capture(pose: "straight", variant: nil),                        // bare-set sweep: REPLACED
            capture(pose: "left", variant: nil),                            // bare-set sweep: REPLACED
            capture(pose: "straight", variant: nil, isCorrection: true),    // deliberate correction: SURVIVES
            capture(pose: "straight", variant: "sunglasses")                // other set: untouched
        ]
        model.scopeRecapture(existing: existing, variant: nil)   // redo the bare base set
        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)     // one fresh bare-set sweep capture

        let captures = model.currentPerson()?.captures ?? []
        XCTAssertTrue(captures.contains { $0.isCorrection },
                      "deliberate corrections survive a bare-set recapture (finding 8)")
        XCTAssertTrue(captures.contains { $0.variant == "sunglasses" },
                      "the other (sunglasses) set survives untouched")
        XCTAssertFalse(captures.contains { $0.variant == nil && !$0.isCorrection && $0.pose == "left" },
                       "the scoped set's old sweep captures are dropped (the fresh pass replaces them)")
        XCTAssertEqual(captures.filter { $0.variant == nil && !$0.isCorrection }.count, 1,
                       "exactly the one fresh sweep capture remains in the scoped set")
    }

    // MARK: - Single-look recapture from the person card (item 3, the data-loss fix)

    /// A captures-only seed for the single-look tests: a distinct embedding per capture (seed in slot 0) so
    /// each survivor is identifiable by its vector, plus the labelled pose/variant/correction.
    private func seededCapture(pose: String, variant: String?, isCorrection: Bool = false,
                               seed: Float, score: Double = 0.9) -> QualityCapture {
        var v = [Float](repeating: 0, count: 512); v[0] = seed
        return QualityCapture(pose: pose, embedding: try! Embedding(values: v), score: score, yaw: 0, pitch: 0,
                              variant: variant, occludesEyes: false, isCorrection: isCorrection)
    }

    func test_seedSingleLookRecapture_seedsTheGridCompleteAndEntersSinglePoseRedo() {
        // The fix's core: seeding the scoped set back into the grid makes it read COMPLETE, so the otherwise
        // empty-harvest stray-tap guard (finding 10) HONOURS the single-pose redo instead of declining it.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: UUID(), name: "Annie")
        model.countdownTickSeconds = tinyTick
        let clock = TestClock(); model.now = clock.read

        // A full bare base set (one capture per cell) is the existing person.
        let existing = EnrolmentModel.allPoses.enumerated().map {
            seededCapture(pose: $1.name, variant: nil, seed: Float($0 + 1))
        }
        model.seedSingleLookRecapture(existing: existing, variant: nil, pose: .left)
        drainMain()

        // The redo is HONOURED (not the empty-harvest no-op): the model is hunting exactly the tapped look.
        XCTAssertEqual(model.phase, .recapturing(.left),
                       "a card tile tap on a complete seeded set enters the single-pose redo")
        // Every OTHER look survives in the live grid; only the tapped one is dropped to be re-hunted.
        let captures = model.currentPerson()?.captures ?? []
        XCTAssertFalse(captures.contains { $0.pose == "left" },
                       "the tapped look is dropped (it is being re-recorded)")
        XCTAssertEqual(captures.count, EnrolmentModel.allPoses.count - 1,
                       "every other look in the set is preserved while the one is redone")
    }

    func test_seedSingleLookRecapture_redoReplacesOnlyThatLook_keepsAllOtherLooksAndSets() {
        // THE INVARIANT (item 3): a single-look redo replaces EXACTLY the tapped look and preserves every
        // other look in the set AND every other set — no clobber, no count drop. Seed a person with a full
        // bare set, a full "reading glasses" set, and a deliberate correction; redo ONE bare look; commit.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: UUID(), name: "Annie")
        model.countdownTickSeconds = tinyTick
        let clock = TestClock(); model.now = clock.read

        var existing: [QualityCapture] = []
        // Bare base set: one capture per cell. Identity is tracked by the capture `id` (the embedding is L2
        // -normalised on init, so a single-non-zero seed normalises to 1.0 and can't distinguish captures —
        // the stable `id` is the right identity handle, and the one the sidecar lifecycle keys on anyway).
        for (i, pose) in EnrolmentModel.allPoses.enumerated() {
            existing.append(seededCapture(pose: pose.name, variant: nil, seed: Float(i + 1)))
        }
        let oldLeftID = existing.first { $0.variant == nil && $0.pose == "left" }!.id
        let oldRightID = existing.first { $0.variant == nil && $0.pose == "right" }!.id
        // Reading-glasses set: one capture per cell.
        for (i, pose) in EnrolmentModel.allPoses.enumerated() {
            existing.append(seededCapture(pose: pose.name, variant: "reading glasses", seed: Float(i + 21)))
        }
        let oldGlassesStraightID = existing.first { $0.variant == "reading glasses" && $0.pose == "straight" }!.id
        // A deliberate correction on the bare `.straight` cell — must survive untouched (finding 8).
        existing.append(seededCapture(pose: "straight", variant: nil, isCorrection: true, seed: 99))
        let oldCorrectionID = existing.first { $0.isCorrection }!.id

        let beforeBare = existing.filter { $0.variant == nil && !$0.isCorrection }.count          // 10
        let beforeGlasses = existing.filter { $0.variant == "reading glasses" }.count             // 10
        let beforeCorrections = existing.filter { $0.isCorrection }.count                         // 1

        model.seedSingleLookRecapture(existing: existing, variant: nil, pose: .left)
        drainMain()
        // Arm + redo the one look. The fresh capture carries a BRAND-NEW id, so we can prove it REPLACED the
        // old `.left` (whose id is gone) rather than added a duplicate.
        arm(model)
        captureSlot(model, clock, pipeline, pose: .left)
        drainMain()

        let after = model.finishedPerson()?.captures ?? model.currentPerson()?.captures ?? []

        // Counts: every set holds the same number of looks as before — no drop, no duplication.
        XCTAssertEqual(after.filter { $0.variant == nil && !$0.isCorrection }.count, beforeBare,
                       "the bare set still has all its looks (the redone one replaced, not added)")
        XCTAssertEqual(after.filter { $0.variant == "reading glasses" }.count, beforeGlasses,
                       "the reading-glasses set survives untouched")
        XCTAssertEqual(after.filter { $0.isCorrection }.count, beforeCorrections,
                       "the deliberate correction survives a single-look redo (finding 8)")

        // Identity (by stable capture id): the bare `.left` look is a NEW capture (the old id is gone); every
        // OTHER look — bare, glasses, and the correction — keeps its original id, untouched.
        let newLeft = after.first { $0.variant == nil && !$0.isCorrection && $0.pose == "left" }
        XCTAssertNotNil(newLeft, "the redone bare `.left` look is present")
        XCTAssertNotEqual(newLeft?.id, oldLeftID, "the bare `.left` look was REPLACED (a new capture id)")
        XCTAssertFalse(after.contains { $0.id == oldLeftID }, "the old `.left` capture is gone, not duplicated")
        XCTAssertTrue(after.contains { $0.id == oldRightID },
                      "an untouched bare look keeps its original capture id")
        XCTAssertTrue(after.contains { $0.id == oldCorrectionID },
                      "the correction keeps its original capture id")
        XCTAssertTrue(after.contains { $0.id == oldGlassesStraightID },
                      "the other set's looks keep their original capture ids")
    }

    func test_seedSingleLookRecapture_redoOfAVariantSet_keepsBareAndOtherSets() {
        // Symmetric to the bare-set test: redoing one look of a VARIANT set keeps the bare set and any other
        // variant untouched, and re-tags the replacement with that variant's eyewear context.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: UUID(), name: "Annie")
        model.countdownTickSeconds = tinyTick
        let clock = TestClock(); model.now = clock.read

        var existing: [QualityCapture] = []
        for (i, pose) in EnrolmentModel.allPoses.enumerated() {
            existing.append(seededCapture(pose: pose.name, variant: nil, seed: Float(i + 1)))
        }
        for (i, pose) in EnrolmentModel.allPoses.enumerated() {
            existing.append(seededCapture(pose: pose.name, variant: "reading glasses", seed: Float(i + 21)))
        }
        let oldGlassesStraightID = existing.first { $0.variant == "reading glasses" && $0.pose == "straight" }!.id
        let bareStraightID = existing.first { $0.variant == nil && $0.pose == "straight" }!.id

        model.seedSingleLookRecapture(existing: existing, variant: "reading glasses", pose: .straight)
        drainMain()
        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)
        drainMain()

        let after = model.finishedPerson()?.captures ?? model.currentPerson()?.captures ?? []
        XCTAssertEqual(after.filter { $0.variant == nil }.count, EnrolmentModel.allPoses.count,
                       "the bare set survives a variant-set single-look redo untouched")
        XCTAssertEqual(after.filter { $0.variant == "reading glasses" }.count, EnrolmentModel.allPoses.count,
                       "the variant set keeps all its looks (the redone one replaced, not added)")
        // Identity (by id): the bare `.straight` look is UNTOUCHED, the variant `.straight` was REPLACED with a
        // fresh capture (new id), and that replacement is tagged with its variant.
        XCTAssertTrue(after.contains { $0.id == bareStraightID },
                      "the bare `.straight` look is untouched when a variant `.straight` is redone")
        let newGlassesStraight = after.first { $0.variant == "reading glasses" && $0.pose == "straight" }
        XCTAssertNotNil(newGlassesStraight, "the redone variant look is present and tagged with its variant")
        XCTAssertNotEqual(newGlassesStraight?.id, oldGlassesStraightID,
                          "the variant `.straight` look was REPLACED (a new capture id)")
        XCTAssertFalse(after.contains { $0.id == oldGlassesStraightID },
                       "the old variant `.straight` capture is gone, not duplicated")
    }

    func test_seedSingleLookRecapture_leavingWithoutRedo_losesNothing() {
        // FAIL-CLOSED on cancel: if the operator opens the single-look redo and leaves WITHOUT capturing, the
        // seeded set is exactly the original — no look and no set is lost.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: UUID(), name: "Annie")
        model.countdownTickSeconds = tinyTick
        let clock = TestClock(); model.now = clock.read

        var existing: [QualityCapture] = []
        for (i, pose) in EnrolmentModel.allPoses.enumerated() {
            existing.append(seededCapture(pose: pose.name, variant: nil, seed: Float(i + 1)))
        }
        existing.append(seededCapture(pose: "straight", variant: "sunglasses", seed: 50))
        let beforeCount = existing.count

        model.seedSingleLookRecapture(existing: existing, variant: nil, pose: .left)
        drainMain()
        // The tapped look is momentarily dropped while hunting; the saved person on a CANCEL must still carry
        // every preserved look (other sets) plus every still-seated look in the scoped set.
        let onCancel = model.currentPerson()?.captures ?? []
        XCTAssertEqual(onCancel.count, beforeCount - 1,
                       "only the in-flight redone look is momentarily absent; nothing else is lost on cancel")
        XCTAssertTrue(onCancel.contains { $0.variant == "sunglasses" },
                      "the other set is fully preserved if the redo is cancelled")
        // Mirror the PRODUCTION abandon path: EnrolmentView.commit() for a recapture session persists
        // `finishedPerson()` (complete-only), not `currentPerson()`. A mid-redo abandon leaves the scoped
        // set one look short, so `finishedPerson()` is nil and nothing is written.
        XCTAssertNil(model.finishedPerson(),
                     "a mid-redo abandon saves nothing — the existing full set on disk is never clobbered with a partial")
    }

    // MARK: - Add-a-look inline rename (item 53)

    func test_renameActiveVariant_renamesTheScopedNewLook() {
        // The add-a-look journey scopes a recapture to a NEW variant ("New look"); the journey's first screen
        // renames it inline. The rename retags the active pass so its captures land under the chosen name.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: UUID(), name: "Annie")
        model.scopeRecapture(existing: [], variant: "New look")
        drainMain()
        XCTAssertEqual(model.activeVariant, "New look")

        model.renameActiveVariant(to: "Reading glasses")
        drainMain()
        XCTAssertEqual(model.activeVariant, "Reading glasses", "the active variant is renamed in place")
        XCTAssertTrue(model.isVariantNameTaken("Reading glasses"))
        XCTAssertFalse(model.isVariantNameTaken("New look"), "the old default name is gone")
    }

    func test_renameActiveVariant_ignoresBlankAndUnchanged() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: UUID(), name: "Annie")
        model.scopeRecapture(existing: [], variant: "New look")
        drainMain()

        model.renameActiveVariant(to: "   ")        // blank -> no-op
        drainMain()
        XCTAssertEqual(model.activeVariant, "New look")
        model.renameActiveVariant(to: "New look")   // unchanged -> no-op
        drainMain()
        XCTAssertEqual(model.activeVariant, "New look")
    }

    func test_scopeRecapture_doesNotPublishActiveVariantSynchronously_soTheViewMustSeedFromTheScopedName() {
        // ROOT-CAUSE PIN for the item-53 BLANK NAME FIELD (wave-9b). The add-a-look journey mints a default look
        // name ("New look") and pushes `EnrolmentView(scopedTo: "New look", addingNewLook: true)`, whose init runs
        // `scopeRecapture(variant:)`. That call sets the working variant under the lock SYNCHRONOUSLY but assigns
        // the published `activeVariant` on a deferred `DispatchQueue.main.async` hop — so RIGHT AFTER the call (the
        // instant `EnrolmentView.onAppear` fires) `activeVariant` is STILL NIL. A view seeding its inline name
        // field from `model.activeVariant ?? ""` at onAppear therefore seeded to EMPTY — the blank form Carl saw.
        // This pins that synchronous nil, so the field's fix (seed from the in-hand `scopedTo` name, NOT from the
        // async `activeVariant`) can never silently regress back to the async read.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: UUID(), name: "Annie")
        model.scopeRecapture(existing: [], variant: "New look")
        // NO drainMain() here ON PURPOSE: this is the onAppear instant. The deferred main-queue assignment has not
        // run, so the published mirror the OLD seed read is still nil — proof a view must not seed from it.
        XCTAssertNil(model.activeVariant,
                     "activeVariant is assigned on a deferred main hop, so it is still nil at the onAppear instant")
        // The scoped name handed into the view (the minted default) is the synchronous, non-empty value the fixed
        // seed reads — never blank — so the add-a-look first screen shows "New look" ready to edit.
        let scopedName = "New look"
        XCTAssertFalse(scopedName.isEmpty, "the minted scoped name is non-empty, so the seeded field is never blank")
        // After the async hop lands, the published mirror catches up to exactly that scoped name (the later inline
        // rename then commits through renameActiveVariant against this same value).
        drainMain()
        XCTAssertEqual(model.activeVariant, scopedName,
                       "the deferred assignment catches up to the scoped name a runloop later")
    }

    func test_renameActiveVariant_refusesClashWithAnotherSet() {
        // A name already held by another of this person's sets must be refused (no silent merge): the bare
        // base set plus a banked "sunglasses" set, with the active pass on a fresh "New look" — renaming it to
        // "sunglasses" is rejected and the active variant keeps its prior name.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)                       // base set -> review
        model.beginVariant(named: "sunglasses", occludesEyes: true)
        drainMain()
        for pose in EnrolmentModel.directedOrder { captureSlot(model, clock, pipeline, pose: pose) }
        drainMain()
        model.beginVariant(named: "New look", occludesEyes: false)  // the add-a-look pass
        drainMain()
        XCTAssertEqual(model.activeVariant, "New look")

        model.renameActiveVariant(to: "sunglasses")   // clashes with the banked set
        drainMain()
        XCTAssertEqual(model.activeVariant, "New look", "a clash is refused; the prior name stays")
    }

    // MARK: - Review set selector + cross-set retake (feedback item 4)

    func test_retake_inActiveSet_isAPlainRecapture() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        drainMain()
        XCTAssertEqual(model.phase, .review)

        model.retake(.straight, inSet: nil)   // the active (base) set
        drainMain()
        XCTAssertEqual(model.phase, .recapturing(.straight))
        XCTAssertNil(model.thumbnails[.straight], "the redone slot's thumbnail is dropped")
        XCTAssertNil(model.activeVariant, "no set swap happened — base stays active")
    }

    func test_retake_inBankedSet_swapsItActive_andScopesTheRedo() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)                       // base set -> review
        model.beginVariant(named: "sunglasses", occludesEyes: true)
        drainMain()
        for pose in EnrolmentModel.directedOrder {                  // sunglasses set -> review
            captureSlot(model, clock, pipeline, pose: pose)
        }
        drainMain()
        XCTAssertEqual(model.phase, .review)
        XCTAssertEqual(model.activeVariant, "sunglasses")
        XCTAssertEqual(model.reviewSets.count, 2, "the selector offers Bare + sunglasses")

        // Retake a BASE look while the sunglasses set is active: the base set swaps back in as the
        // active pass and the redo hunts just that one cell.
        model.retake(.left, inSet: nil)
        drainMain()
        XCTAssertEqual(model.phase, .recapturing(.left))
        XCTAssertNil(model.activeVariant, "the base set is the active pass again")
        XCTAssertEqual(model.completedVariants, ["sunglasses"], "the sunglasses set is banked, intact")
        XCTAssertNotNil(model.bankedReview(for: .straight, variant: "sunglasses"),
                        "the banked sunglasses snapshots survive the swap")
        XCTAssertNotNil(model.thumbnails[.straight], "the restored base thumbnails are live again")
        XCTAssertNil(model.thumbnails[.left], "except the redone cell, which is hunting")

        // The redo commits and returns to review (it started there); the person carries BOTH sets.
        captureSlot(model, clock, pipeline, pose: .left)
        drainMain()
        XCTAssertEqual(model.phase, .review)
        let captures = model.currentPerson()?.captures ?? []
        XCTAssertEqual(captures.count, EnrolmentModel.allPoses.count * 2,
                       "base + sunglasses both persist in full after a cross-set retake")
        let freshLeft = captures.filter { $0.variant == nil && $0.pose == "left" }
        XCTAssertEqual(freshLeft.count, 1, "exactly one (fresh) base left capture")
        XCTAssertEqual(freshLeft.first?.occludesEyes, false,
                       "the redone base capture carries the base set's eyes-visible context")
        XCTAssertEqual(captures.filter { $0.variant == "sunglasses" }.count,
                       EnrolmentModel.allPoses.count, "the sunglasses set is untouched")
        XCTAssertTrue(captures.filter { $0.variant == "sunglasses" }.allSatisfy(\.occludesEyes))
    }

    func test_retake_backIntoTheBankedVariant_commitsWithItsTags() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        model.beginVariant(named: "sunglasses", occludesEyes: true)
        drainMain()
        for pose in EnrolmentModel.directedOrder {
            captureSlot(model, clock, pipeline, pose: pose)
        }
        // Swap to base and back to sunglasses, redoing one sunglasses look.
        model.retake(.up, inSet: nil)
        drainMain()
        captureSlot(model, clock, pipeline, pose: .up)   // base redo commits -> review
        drainMain()
        model.retake(.up, inSet: "sunglasses")
        drainMain()
        XCTAssertEqual(model.phase, .recapturing(.up))
        XCTAssertEqual(model.activeVariant, "sunglasses", "the banked variant swapped back in")
        captureSlot(model, clock, pipeline, pose: .up)
        drainMain()
        let captures = model.currentPerson()?.captures ?? []
        let redone = captures.filter { $0.variant == "sunglasses" && $0.pose == "up" }
        XCTAssertEqual(redone.count, 1)
        XCTAssertEqual(redone.first?.occludesEyes, true,
                       "the redone capture is tagged with the restored set's eyewear context")
        XCTAssertEqual(captures.count, EnrolmentModel.allPoses.count * 2, "no set lost a capture")
    }

    func test_retake_unknownSet_orMidHarvest_isANoOp() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        drainMain()
        model.retake(.straight, inSet: "never recorded")
        drainMain()
        XCTAssertEqual(model.phase, .review, "a set this session never recorded cannot be retaken")

        // Mid-harvest (fresh model): a cross-set retake is refused outright (review-only swap).
        let (second, clock2) = makeModel(pipeline: pipeline)
        arm(second)
        captureSlot(second, clock2, pipeline, pose: .straight)
        second.retake(.straight, inSet: "sunglasses")
        drainMain()
        XCTAssertEqual(second.phase, .harvesting, "no swap outside review")
    }

    func test_bankedReviewSnapshots_zeroedOnTeardown() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        model.beginVariant(named: "reading glasses")
        drainMain()
        XCTAssertNotNil(model.bankedReview(for: .straight, variant: nil),
                        "the banked base pass's snapshots are readable for the selector")
        model.zeroAllSnapshots()
        drainMain()
        XCTAssertNil(model.bankedReview(for: .straight, variant: nil),
                     "banked snapshots obey the same memory-only zeroing invariant (ADR-0004)")
    }

    // MARK: - Encrypted face-crop sidecar writes (ADR-0007)

    /// Records `put` calls; everything else is inert. The store's own crypto/lifecycle is covered by
    /// `CaptureSidecarStoreTests` — here we only pin WHEN the model writes and under WHICH key.
    private final class RecordingSidecarStore: CaptureSidecarStoring {
        private(set) var puts: [(id: UUID, bytes: Int, matcherRect: CGRect?)] = []
        func put(_ jpegData: Data, forCaptureID id: UUID, matcherRect: CGRect?) throws {
            puts.append((id, jpegData.count, matcherRect))
        }
        func loadSidecar(forCaptureID id: UUID) throws -> SidecarImage {
            throw StoreError.itemNotFound(id)
        }
        func hasSidecar(forCaptureID id: UUID) -> Bool { puts.contains { $0.id == id } }
        func shred(captureIDs: Set<UUID>) throws {}
        func reconcile(liveCaptureIDs: Set<UUID>) {}
        func loadForReEmbedding(forCaptureID id: UUID) throws -> SidecarImage {
            throw StoreError.itemNotFound(id)
        }
        func stats() -> (count: Int, bytes: Int) { (puts.count, 0) }
    }

    func test_commitWindow_sealsTheMatcherCropSidecar_keyedByTheCaptureId() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let sidecars = RecordingSidecarStore()
        let model = EnrolmentModel(pipeline: pipeline, sidecars: sidecars)
        model.countdownTickSeconds = tinyTick
        let clock = TestClock()
        model.now = clock.read

        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)
        drainMain()

        XCTAssertEqual(sidecars.puts.count, 1, "one committed capture writes exactly one sidecar")
        XCTAssertGreaterThan(sidecars.puts.first?.bytes ?? 0, 0, "the sidecar carries real JPEG bytes")
        let committedID = model.currentPerson()?.captures.first?.id
        XCTAssertEqual(sidecars.puts.first?.id, committedID,
                       "the sidecar is keyed 1:1 by the committed capture's id")
        // Since the b2 wave (stack item 10-B) the sealed image is the MASKED context crop, so the put
        // carries the matcher rect locating the aligned crop within it — and it matches the in-memory
        // review snapshot's rect exactly (one mask, one geometry, two consumers).
        let snapshotRect = model.review(for: .straight)?.matcherRect
        XCTAssertNotNil(sidecars.puts.first?.matcherRect,
                        "the enrolment sidecar is the masked context crop + matcherRect")
        XCTAssertEqual(sidecars.puts.first?.matcherRect, snapshotRect,
                       "the sidecar's matcher rect IS the review snapshot's rect")
    }

    // MARK: - Subject-only preview blur (spec §10 b2 slice 1, #193)

    func test_preview_preArm_publishesThePlainFrame() {
        // Before Start (and during the countdown) NO mask is applied — no biometric processing runs and
        // the operator needs to frame the person. The published preview is the exact camera frame.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        let frame = qualityFrame()
        model.cameraSession(model.camera, didOutput: frame)
        drainMain()
        XCTAssertTrue(model.previewImage === frame, "pre-arm preview is the unmodified frame")
    }

    func test_preview_armedWithoutALock_isFullyBlurred() {
        // Armed but no subject lock yet (fail-closed — the trigger is silent then anyway): the preview
        // is the full-frame blur, never the sharp frame.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, _) = makeModel(pipeline: pipeline)
        arm(model)
        let frame = qualityFrame()
        pipeline.nextFace = nil   // no face -> no candidate -> nothing locks
        model.cameraSession(model.camera, didOutput: frame)
        drainMain()
        let preview = model.previewImage
        XCTAssertNotNil(preview)
        XCTAssertFalse(preview === frame, "the armed preview is a composite, not the raw frame")
        // The checkerboard's contrast collapses under the blur — sample the centre.
        XCTAssertGreaterThan(pixelDelta(preview!, frame, x: 100, y: 100), 10,
                             "with no lock the whole frame is blurred")
    }

    func test_preview_armedWithALock_keepsTheSubjectSharp_blursTheEdges() {
        // A locked subject (face at (40,40,100,100) in the 200px frame): the face centre stays sharp,
        // the frame's far corner is blurred. The region is the lock's box expanded by the margin dial.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, _) = makeModel(pipeline: pipeline)
        arm(model)
        let frame = qualityFrame()
        pipeline.nextFace = face(for: .straight)   // locks instantly on a fresh arm
        model.cameraSession(model.camera, didOutput: frame)
        drainMain()
        let preview = model.previewImage
        XCTAssertNotNil(preview)
        XCTAssertFalse(preview === frame)
        XCTAssertLessThanOrEqual(pixelDelta(preview!, frame, x: 90, y: 90), 2,
                                 "the locked subject's face stays sharp in the preview")
        XCTAssertGreaterThan(pixelDelta(preview!, frame, x: 2, y: 2), 10,
                             "outside the subject region the preview is blurred")
    }

    /// Max per-channel difference between two images' pixels at top-left-origin (x, y).
    private func pixelDelta(_ a: CGImage, _ b: CGImage, x: Int, y: Int) -> Int {
        func sample(_ image: CGImage) -> [Int] {
            var data = [UInt8](repeating: 0, count: 4)
            let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y),
                                       width: image.width, height: image.height))
            return [Int(data[0]), Int(data[1]), Int(data[2])]
        }
        let pa = sample(a), pb = sample(b)
        return zip(pa, pb).map { abs($0 - $1) }.max() ?? 0
    }

    func test_noSidecarStore_commitsStillWork() {
        // nil sidecars (tests/previews): the capture path is unchanged — no write, no crash.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        captureSlot(model, clock, pipeline, pose: .straight)
        drainMain()
        XCTAssertEqual(model.currentPerson()?.captures.count, 1)
    }

    // MARK: - Directed capture (item C: one active target; only it accepts; advance + skip)

    /// Only the ACTIVE target accepts. With `.straight` (the first directed target) active, a clean LEFT face
    /// repeated past the streak + window must NOT fill `.left` (or any non-target), and must not embed — a
    /// matching-but-non-target pose never even opens a window under direction.
    func test_directed_onlyActiveTargetIsAccepted_nonTargetPoseRejected() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        // The first armed frame publishes the active target. Push a clean LEFT face — a real pose, but NOT
        // the active target (which is `.straight`) — past the streak and across a full window.
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .left)) }
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: face(for: .left))
        drainMain()
        XCTAssertNil(model.thumbnails[.left], "a non-target pose must not fill its slot under direction")
        XCTAssertNil(model.thumbnails[.straight], "and the active target is unaffected by the off-angle frames")
        XCTAssertNil(model.windowingPose, "no window ever opened for the non-target pose")
        XCTAssertEqual(pipeline.embedCount, 0, "a non-target pose never embeds")
    }

    /// Active-target frames fill it, THEN the cursor advances to the next directed pose and the nudge updates.
    func test_directed_activeTargetFramesFillIt_thenAdvance() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        drainMain()
        XCTAssertEqual(model.activeTargetPose, .straight, "the sweep opens on the first directed pose")
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertNotNil(model.thumbnails[.straight], "the active target fills")
        // The re-centre beat now holds: the next pose is WITHHELD until the subject looks straight again.
        XCTAssertTrue(model.isAwaitingRecentre, "after a pose banks the model waits for re-centre")
        XCTAssertNil(model.activeTargetPose, "no next target is announced during the re-centre beat")
        XCTAssertEqual(model.nudge, EnrolmentModel.recentrePrompt, "the beat asks the subject to look straight")
        // Once re-centred, the cursor advances to the next directed pose (straight -> smile per directedOrder),
        // and the published active target + nudge follow.
        recentre(model, clock, pipeline)
        XCTAssertEqual(model.activeTargetPose, .smile, "after re-centre the cursor advances to the next directed pose")
        XCTAssertEqual(model.nudge, EnrolmentPose.smile.nudge, "the nudge updates to the new target's text")
    }

    /// The observed advance order is EXACTLY `directedOrder`, and the final advance enters review.
    func test_directed_advanceOrderMatchesDirectedSequence() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        var observed: [EnrolmentPose] = []
        for _ in 0..<EnrolmentModel.directedOrder.count {
            // Between poses the re-centre beat withholds the next target; drive it so the next active target
            // is published before we read it.
            if model.isAwaitingRecentre { recentre(model, clock, pipeline) }
            drainMain()
            guard let target = model.activeTargetPose else { break }
            observed.append(target)
            // Fill exactly the current active target (face(for:) the published target).
            captureSlot(model, clock, pipeline, pose: target)
        }
        XCTAssertEqual(observed, EnrolmentModel.directedOrder,
                       "the directed sweep advances through poses in directedOrder exactly")
        drainMain()
        XCTAssertEqual(model.phase, .review, "the final advance enters review")
        XCTAssertNil(model.activeTargetPose, "review clears the active target")
    }

    /// Skip-after-timeout never traps the flow and leaves a retakeable gap. With the FIRST target stuck
    /// (only off-angle frames, lock held), advancing the clock past `directedSkipSeconds` skips it: the slot
    /// stays empty, the cursor advances, and after the sweep the skipped pose is a review gap a recapture
    /// refills.
    func test_directed_skipAfterTimeout_neverTraps_leavesRetakeableGap() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        drainMain()
        XCTAssertEqual(model.activeTargetPose, .straight)
        // Hold an OFF-ANGLE (limbo) subject so the lock stays alive but the target never fills. Advance the
        // clock in sub-grace steps so the lock never lapses (a lock-lost frame would restamp the skip clock),
        // accumulating past directedSkipSeconds.
        pushOffAngleHolding(model, pipeline,
                            forAtLeast: EnrolmentModel.directedSkipSeconds + 1.0, clock: clock)
        drainMain()
        XCTAssertNil(model.thumbnails[.straight], "the stuck target's slot stays empty after a skip")
        XCTAssertNotEqual(model.activeTargetPose, .straight,
                          "the cursor advanced past the skipped target (flow not trapped)")

        // Drive the rest of the sweep to exhaustion so we reach review with the skipped pose as a gap.
        var guardCount = 0
        while model.phase == .harvesting, guardCount < 40 {
            guardCount += 1
            // The re-centre beat withholds the next target between poses; drive it first so a target is published.
            if model.isAwaitingRecentre { recentre(model, clock, pipeline) }
            drainMain()
            guard let target = model.activeTargetPose else {
                // No active target but still harvesting: one more frame trips the terminal review rule.
                pushFrame(model, pipeline, face: face(for: .straight))
                drainMain()
                break
            }
            captureSlot(model, clock, pipeline, pose: target)
        }
        XCTAssertEqual(model.phase, .review, "an exhausted sweep with a skipped pose still reaches review")
        XCTAssertNil(model.thumbnails[.straight], "the skipped pose is a review gap (empty, retakeable)")

        // The gap is retakeable: a recapture of the skipped pose refills it.
        model.recapture(.straight)
        drainMain()
        captureSlot(model, clock, pipeline, pose: .straight)
        XCTAssertNotNil(model.thumbnails[.straight], "the skipped review gap can be retaken")
    }

    /// The skip never preempts an OPEN, on-angle window: STEP 1's elapsed-window COMMIT runs before the skip
    /// check, and the skip check is structurally gated on `captureWindow == nil`. With a window open, advancing
    /// just past `captureWindow` (but within the subject-lock grace, so the on-angle commit holds) commits the
    /// slot — the skip can never fire while a window is open. (The skip timeout is far longer than the lock
    /// grace, so a window can never simultaneously out-live the skip timeout AND keep its lock; the structural
    /// gate, not the clock race, is what guarantees the invariant.)
    func test_directed_skipDoesNotFireMidWindow() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        // Open a window on the active target (`.straight`) with qualifying frames.
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .straight)) }
        drainMain()
        XCTAssertEqual(model.windowingPose, .straight, "a window is open on the active target")
        // Advance just past captureWindow (within the lock grace), then push one on-angle frame: STEP 1's
        // elapsed-window commit runs first (the skip is gated on no open window), so the slot COMMITS.
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        XCTAssertNotNil(model.thumbnails[.straight],
                        "an open on-angle window commits its slot; the skip never preempts it")
        XCTAssertNil(model.windowingPose, "the window committed (it was not skipped)")
    }

    /// Partial-save survives direction: fill two targets, skip the rest, and `currentPerson()` returns a
    /// savable partial with exactly the two filled captures in canonical `allPoses` order.
    func test_directed_partialSaveAfterSkips() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        drainMain()
        // Fill the first two directed targets (straight, smile).
        captureSlot(model, clock, pipeline, pose: .straight)
        captureSlot(model, clock, pipeline, pose: .smile)
        // Now skip every remaining target by holding off-angle past the skip timeout, repeatedly, until the
        // sweep exhausts to review (each skip needs the clock to advance past directedSkipSeconds again).
        var guardCount = 0
        while model.phase == .harvesting, guardCount < 20 {
            guardCount += 1
            // Between poses the re-centre beat withholds the next target AND suspends the skip-timeout; drive
            // it first so a real target is armed and the off-angle hold below can skip it.
            if model.isAwaitingRecentre { recentre(model, clock, pipeline) }
            drainMain()
            guard model.activeTargetPose != nil else {
                // No active target but still harvesting: one frame trips the terminal review rule.
                pushFrame(model, pipeline, face: limboFace())
                drainMain()
                break
            }
            // Hold a LIMBO face (matches no slot) past the skip timeout to skip the current target.
            pushOffAngleHolding(model, pipeline,
                                forAtLeast: EnrolmentModel.directedSkipSeconds + 1.0, clock: clock)
        }
        drainMain()
        let person = model.currentPerson()
        XCTAssertNotNil(person, "a partial (two looks) is savable")
        XCTAssertEqual(person?.captures.count, 2, "exactly the two filled looks are saved")
        // Canonical save order is allPoses (straight before smile), NOT directedOrder presentation order.
        XCTAssertEqual(person?.captures.map(\.pose), ["straight", "smile"],
                       "the partial saves in canonical allPoses order, not the directed sweep order")
    }

    /// Item 3 single-look redo still works under the directed model: it rides the `.recapturing` branch, a
    /// non-target face does not refill it, the target face does, it returns to review with every other
    /// seeded + preserved capture intact, and `activeTargetPose` is nil throughout (recapture pulse is the
    /// recapture slot, not the directed cursor).
    func test_item3_singleLookRedo_stillWorks_underDirectedModel() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        // A full existing set across two looks (so we can assert the OTHERS survive).
        let full = EnrolmentModel.allPoses.map {
            QualityCapture(pose: $0.name, embedding: unitEmbedding(), score: 0.8, yaw: 0, pitch: 0,
                           variant: nil, occludesEyes: false)
        }
        model.seedSingleLookRecapture(existing: full, variant: nil, pose: .left)
        drainMain()
        XCTAssertEqual(model.phase, .recapturing(.left), "single-look redo enters recapture for that look")
        XCTAssertNil(model.activeTargetPose, "the directed active target is nil during a single-look redo")

        // Arm capture so frames are processed (Start does NOT change the recapture phase; armDirectedTarget is
        // a no-op while recapturing, so the active target stays nil — the redo pulses via the recapture slot).
        arm(model)
        XCTAssertEqual(model.phase, .recapturing(.left), "arming does not disturb the in-flight redo")
        XCTAssertNil(model.activeTargetPose, "arming during a redo leaves the directed active target nil")

        // A non-.left face does NOT refill it (only the redone look is wanted).
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .right)) }
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: face(for: .right))
        drainMain()
        XCTAssertNil(model.thumbnails[.left], "a non-target face does not refill the redone look")
        XCTAssertNil(model.activeTargetPose, "still nil — recapture never consults the directed cursor")

        // The .left face refills it and returns to review with every other look intact (no data loss).
        captureSlot(model, clock, pipeline, pose: .left)
        XCTAssertEqual(model.phase, .review, "the redo returns to review")
        let person = model.currentPerson()
        XCTAssertEqual(person?.captures.count, EnrolmentModel.allPoses.count,
                       "every other seeded look survives the single-look redo")
    }

    /// The active-target cell pulses while every other empty cell stays quiet (the overlay's `isPulsing`
    /// expression), the window keeps the pulse seamless on the same cell, and on commit the next cell pulses.
    /// Asserted at the model level (the overlay reads these published values directly).
    func test_directed_activeTargetPulsesWhileOthersQuiet() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        arm(model)
        drainMain()
        // With the active target straight and no window, ONLY straight would pulse (activeTargetPose==straight,
        // windowingPose nil). The overlay pulses a cell when windowingPose|activeRecaptureSlot|activeTargetPose
        // == pose, so this is exactly "straight pulses, others quiet".
        XCTAssertEqual(model.activeTargetPose, .straight)
        XCTAssertNil(model.windowingPose, "no window yet, so the pulse is the active-target cue alone")

        // Open a window on the active target: windowingPose becomes the SAME pose, so the pulse is seamless.
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .straight)) }
        drainMain()
        XCTAssertEqual(model.windowingPose, .straight, "the window pose matches the active target — seamless pulse")
        XCTAssertEqual(model.activeTargetPose, .straight)

        // On commit the window clears and the model enters the RE-CENTRE beat: the active-target pulse is
        // dropped (no next cell pulses yet) and the "look straight" prompt is published. The NEXT pose is NOT
        // announced until the subject re-centres.
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        XCTAssertNil(model.windowingPose, "the locking-in cue clears on commit")
        XCTAssertNil(model.activeTargetPose, "no next cell pulses during the re-centre beat")
        XCTAssertEqual(model.nudge, EnrolmentModel.recentrePrompt, "the re-centre beat asks the subject to look straight")

        // Drive the re-centre beat: a held-frontal face arms the next directed target — only NOW does .smile pulse.
        recentre(model, clock, pipeline)
        XCTAssertEqual(model.activeTargetPose, .smile, "after re-centre the next directed cell becomes the active (pulsing) one")
    }

    /// Canonical save order is unchanged by the directed presentation order: filling all slots via the
    /// directed sweep stores them in `allPoses` order, not `directedOrder`.
    func test_directed_canonicalSaveOrderUnchanged() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let (model, clock) = makeModel(pipeline: pipeline)
        fillAllSlots(model, clock, pipeline)
        let finished = model.finishedPerson()
        XCTAssertEqual(finished?.captures.map(\.pose), EnrolmentModel.allPoses.map(\.name),
                       "the directed sweep order does not reorder the persisted template set")
    }

    // MARK: - Helpers

    /// A pipeline whose detection result is controlled per frame. `detectFaces` returns the configured
    /// face (or none); `embed` counts calls and returns a valid unit embedding; `match` is unused here.
    private final class ScriptedPipeline: RecognitionPipeline {
        var nextFace: FaceBox?
        private(set) var embedCount = 0
        init(nextFace: FaceBox?) { self.nextFace = nextFace }
        func detectFaces(in image: CGImage) throws -> [FaceBox] {
            if let f = nextFace { return [f] }
            return []
        }
        func embed(face: CGImage) throws -> Embedding {
            embedCount += 1
            var v = [Float](repeating: 0, count: 512); v[0] = 1
            return try! Embedding(values: v)
        }
        func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
            MatchResult(person: nil, similarity: 0, isMatch: false)
        }
    }

    /// Always reports two faces, to exercise the "exactly one clear face" guard.
    private final class ScriptedTwoFacePipeline: RecognitionPipeline {
        private(set) var embedCount = 0
        func detectFaces(in image: CGImage) throws -> [FaceBox] {
            [FaceBox(rect: CGRect(x: 10, y: 10, width: 60, height: 60), yaw: 0, pitch: 0, roll: 0),
             FaceBox(rect: CGRect(x: 120, y: 120, width: 60, height: 60), yaw: 0, pitch: 0, roll: 0)]
        }
        func embed(face: CGImage) throws -> Embedding {
            embedCount += 1
            var v = [Float](repeating: 0, count: 512); v[0] = 1
            return try! Embedding(values: v)
        }
        func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
            MatchResult(person: nil, similarity: 0, isMatch: false)
        }
    }

    // Synthetic-frame fixtures are byte-identical for a given `side`, but the suite asks for them many
    // hundreds of times (several call sites sit inside `for _ in 0..<n` loops). Re-rendering each one
    // through a fresh CGContext + makeImage() on every call had every EnrolmentModelTests case
    // simultaneously hammering IOSurface decodes; under cross-job contention on the self-hosted CI runner
    // the piled-up makeImage() renders starved the decoder (CGImage [-62]) and crashed the test host,
    // falsely failing whichever cases were in flight (#280). Memoize: render each distinct image ONCE and
    // hand back the cached CGImage. CGImage is immutable + thread-safe to share; the returned pixels are
    // byte-identical to the unmemoized path, so every content assertion still holds. A simple lock guards
    // the static cache for the parallel-test host. Keyed by side per kind (the kinds draw differently).
    private static let fixtureLock = NSLock()
    private static var qualityFrameCache: [Int: CGImage] = [:]
    private static var darkFrameCache: [Int: CGImage] = [:]

    /// A `side`x`side` frame with a high-contrast checkerboard so `CaptureQualityScorer.sharpness` reads high
    /// and `meanLuminance` is mid-bright — the image sub-signals needed for the composite to clear the
    /// capture threshold for an on-target pose. (The Simulator has no real face feed; this drives the scorer
    /// math directly through the model.) Memoized per `side` — see the fixture-cache note above.
    private func qualityFrame(_ side: Int = 200) -> CGImage {
        Self.fixtureLock.lock()
        defer { Self.fixtureLock.unlock() }
        if let cached = Self.qualityFrameCache[side] { return cached }
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cell = 8
        for y in stride(from: 0, to: side, by: cell) {
            for x in stride(from: 0, to: side, by: cell) {
                let on = ((x / cell) + (y / cell)) % 2 == 0
                ctx.setFillColor(red: on ? 0.95 : 0.15, green: on ? 0.95 : 0.15,
                                 blue: on ? 0.95 : 0.15, alpha: 1)
                ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
            }
        }
        let image = ctx.makeImage()!
        Self.qualityFrameCache[side] = image
        return image
    }

    /// A small, dark, featureless frame: low luminance + (with a tiny face) low face fraction, so the
    /// composite stays below the capture threshold. Used to prove sub-threshold frames are skipped.
    /// Memoized per `side` — see the fixture-cache note above.
    private func darkFrame(_ side: Int = 40) -> CGImage {
        Self.fixtureLock.lock()
        defer { Self.fixtureLock.unlock() }
        if let cached = Self.darkFrameCache[side] { return cached }
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.02, green: 0.02, blue: 0.02, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = ctx.makeImage()!
        Self.darkFrameCache[side] = image
        return image
    }

    /// Drain pending `DispatchQueue.main.async` work so assertions see the published mirrors.
    private func drainMain() {
        // Deterministically flush pending DispatchQueue.main.async work before asserting on @Published
        // state (the frame path publishes subjectLockLost / windowingPose / thumbnails to main async).
        // A fixed-time RunLoop pump (run(until: +0.02)) is NOT a guaranteed drain of the main queue: it
        // won on an idle laptop but FLAKED on the loaded CI runner (subjectLockLost read as false, the
        // crash-masked failure serialization later exposed). A FIFO sentinel is order-guaranteed — it runs
        // AFTER every block already enqueued — and load-robust: it waits for completion, not a magic
        // interval. (The model's main hops are leaf assignments, so one sentinel fully drains them.)
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2.0)
    }

    /// A controllable monotonic clock injected into the model's `now`, so best-of-window timing is
    /// deterministic in tests (no wall-clock sleeps). Tests advance it past `captureWindow` to close a
    /// window. Shared by reference so a single instance drives one model.
    private final class TestClock {
        var t: Double = 1000
        func read() -> Double { t }
        func advance(by dt: Double) { t += dt }
    }

    /// A model wired to a controllable clock. Returns both so the test can advance time. The clock starts at
    /// a fixed base so windows open at a known instant. The get-ready countdown tick is shrunk to a tiny
    /// value so `arm()` resolves the count near-instantly and the suite stays fast / non-flaky.
    private func makeModel(pipeline: RecognitionPipeline) -> (EnrolmentModel, TestClock) {
        let model = EnrolmentModel(pipeline: pipeline)
        model.countdownTickSeconds = tinyTick
        let clock = TestClock()
        model.now = clock.read
        return (model, clock)
    }

    /// A near-zero countdown tick so the one-time get-ready countdown completes almost instantly in tests
    /// (the count's behaviour is verified separately; everywhere else we just want past it fast).
    private let tinyTick: Double = 0.001

    /// Arm the model the way the UI does: pick the front camera, tap Start, then run the get-ready countdown
    /// to completion so `isCapturing` is true before the test pushes frames. Shrinks the tick (idempotent if
    /// `makeModel` already did) so the wait is short, then drains main long enough for the 3 ticks to elapse
    /// and the post-count `isCapturing = true` to land.
    private func arm(_ model: EnrolmentModel) {
        model.countdownTickSeconds = tinyTick
        model.selectCamera(.myself)
        model.start()
        // Drain main until the countdown has armed capture (3 tiny ticks + async hops), with a safety bound.
        let deadline = Date().addingTimeInterval(2.0)
        while !model.isCapturing && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(model.isCapturing, "the get-ready countdown should have armed capture")
        XCTAssertNil(model.countdown, "the countdown clears to nil once it arms")
    }

    /// Push one live frame through the delegate with the given detected face. The default camera is front.
    /// This does NOT advance the clock — frames pushed at the same instant land inside one open window.
    private func pushFrame(_ model: EnrolmentModel, _ pipeline: ScriptedPipeline, face: FaceBox?) {
        pipeline.nextFace = face
        model.cameraSession(model.camera, didOutput: qualityFrame())
    }

    /// Hold an OFF-ANGLE subject across at least `forAtLeast` seconds of the injected clock, so the directed
    /// SKIP-AFTER-TIMEOUT (item C) elapses while the subject lock stays alive (a present-but-off-angle parent
    /// re-aiming). The held face is a LIMBO pose (`limboFace`) that matches NO slot at all — so as the cursor
    /// skips from target to target during the hold, it can never accidentally land on a pose this face would
    /// fill. The clock is advanced in SUB-GRACE steps (under `subjectTrackGraceSeconds`) so the lock never
    /// lapses mid-hold (a lock-lost frame would restamp the skip clock and reset the timeout). Each step pushes
    /// a frame, then advances; the final frame after the accumulated time trips STEP 1's skip check.
    private func pushOffAngleHolding(_ model: EnrolmentModel, _ pipeline: ScriptedPipeline,
                                     forAtLeast seconds: Double, clock: TestClock) {
        let step = EnrolmentModel.subjectTrackGraceSeconds * 0.6   // comfortably under the grace
        var elapsed = 0.0
        // First frame establishes/maintains the lock at the current instant.
        pushFrame(model, pipeline, face: limboFace())
        while elapsed < seconds {
            clock.advance(by: step)
            elapsed += step
            pushFrame(model, pipeline, face: limboFace())
        }
        // One more frame at the accumulated time to trip the skip check (STEP 1 runs at the top of harvest).
        pushFrame(model, pipeline, face: limboFace())
    }

    /// A LIMBO face that satisfies NO enrolment slot: yaw 0.25 sits between the straight `center` (0.12) and
    /// the `turn` threshold (0.32), pitch 0 fails every nod/diagonal gate, and a nil smile fails the smile
    /// gate (whose pose window would otherwise admit this yaw). So it keeps the subject lock alive (a stable
    /// box) while never filling any target — exactly what the skip-timeout hold needs. The box matches
    /// `face(for:)`'s 100px-on-200px box so the lock stays continuous if mixed with on-angle frames.
    private func limboFace() -> FaceBox {
        FaceBox(rect: CGRect(x: 40, y: 40, width: 100, height: 100), yaw: 0.25, pitch: 0, roll: 0)
    }

    /// A valid unit embedding for seeding existing captures in recapture tests.
    private func unitEmbedding() -> Embedding {
        var v = [Float](repeating: 0, count: 512); v[0] = 1
        return try! Embedding(values: v)
    }

    /// Open and COMMIT a best-of-window for `pose` in one go: push enough qualifying frames to clear the
    /// stability streak and open the window, then advance the clock past `captureWindow` and push one more
    /// frame so the elapsed-window check at the top of `offer` commits the winner. Mirrors how a real
    /// device fills a slot, but deterministically via the injected clock.
    ///
    /// RE-CENTRE awareness ("snap -> confirm -> re-centre -> next"): if the model is currently waiting for the
    /// subject to look straight again after a previous pose, this first drives that re-centre beat (so the
    /// requested pose becomes the armed target) before capturing — faithful to the real flow, where the
    /// subject must pass back through frontal between looks. Most call sites therefore need no extra step.
    private func captureSlot(_ model: EnrolmentModel, _ clock: TestClock,
                             _ pipeline: ScriptedPipeline, pose: EnrolmentPose) {
        if model.isAwaitingRecentre { recentre(model, clock, pipeline) }
        // Open the window (the >=2 stability streak), all at the same instant so they share one window.
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: pose)) }
        // Close it: jump past the window duration, then push any frame to trip the elapsed check + commit.
        clock.advance(by: EnrolmentModel.captureWindow + 0.01)
        pushFrame(model, pipeline, face: face(for: pose))
        drainMain()
    }

    /// A front-camera face whose yaw/pitch satisfies `pose` (front: y == yaw, p == -pitch), with a box
    /// large enough (relative to the 200px frame) that the face-fraction term keeps imageQuality up. The
    /// values are comfortably past each pose threshold so `matches` classifies the look cleanly.
    ///
    /// Front-camera transform: y = yaw, p = -pitch. A LEFT look needs y < 0 -> yaw < 0; an UP look needs
    /// p > 0 -> pitch < 0. The diagonals supply a clear turn AND nod on both axes, comfortably past the
    /// diagonal gates, AND past the cardinal turn/nod thresholds — that overlap is deliberate: it exercises
    /// the harvest loop's diagonal-over-cardinal preference (a downLeft frame also clears the LEFT gate, yet
    /// must bank as downLeft).
    private func face(for pose: EnrolmentPose) -> FaceBox {
        let rect = CGRect(x: 40, y: 40, width: 100, height: 100)   // 0.5 of the 200px frame width
        switch pose {
        case .straight:  return FaceBox(rect: rect, yaw: 0, pitch: 0, roll: 0)
        case .smile:     return FaceBox(rect: rect, yaw: 0, pitch: 0, roll: 0, smile: 0.9)
        case .left:      return FaceBox(rect: rect, yaw: -0.6, pitch: 0, roll: 0)
        case .right:     return FaceBox(rect: rect, yaw: 0.6, pitch: 0, roll: 0)
        case .up:        return FaceBox(rect: rect, yaw: 0, pitch: -0.5, roll: 0)
        case .down:      return FaceBox(rect: rect, yaw: 0, pitch: 0.5, roll: 0)
        // Diagonals: clear turn AND nod (front: yaw<0 left, pitch<0 up).
        case .upLeft:    return FaceBox(rect: rect, yaw: -0.5, pitch: -0.4, roll: 0)
        case .upRight:   return FaceBox(rect: rect, yaw: 0.5,  pitch: -0.4, roll: 0)
        case .downLeft:  return FaceBox(rect: rect, yaw: -0.5, pitch: 0.4,  roll: 0)
        case .downRight: return FaceBox(rect: rect, yaw: 0.5,  pitch: 0.4,  roll: 0)
        }
    }

    /// A straight (frontal) face of a given pixel side on the 200px test frame. Its face fraction (side/200)
    /// drives `imageQuality` below the scorer's `faceFracRef` (0.40, i.e. 80px), so a SMALLER side yields a
    /// strictly LOWER composite — the lever the within-window "best" tests use to make some frames win.
    /// Sides used together in one test must stay geometrically continuous: co-origin squares overlap at
    /// IoU (small/large)^2, which must clear `subjectTrackIoU` (0.3) or the subject lock reads the size jump
    /// as a different face — 60 vs 80 (0.56) holds the lock; 40 vs 80 (0.25) would break it.
    private func straightFace(side: CGFloat) -> FaceBox {
        FaceBox(rect: CGRect(x: 10, y: 10, width: side, height: side), yaw: 0, pitch: 0, roll: 0)
    }

    /// Drive the RE-CENTRE beat to completion ("snap -> confirm -> re-centre -> next"): after a pose banks,
    /// the model waits for a HELD-FRONTAL face before announcing the next pose. Push a frontal (straight)
    /// face, advance the injected clock past `recentreHoldSeconds`, and push one more frontal frame so the
    /// held-frontal gate satisfies and the next directed target is armed. Mirrors a subject returning their
    /// head to centre between looks. A no-op in practice if the model isn't awaiting re-centre (the frontal
    /// frames simply don't match the next turned pose, so nothing banks).
    private func recentre(_ model: EnrolmentModel, _ clock: TestClock, _ pipeline: ScriptedPipeline) {
        // A first frontal frame starts the hold...
        pushFrame(model, pipeline, face: face(for: .straight))
        // ...advance past the hold duration...
        clock.advance(by: EnrolmentModel.recentreHoldSeconds + 0.01)
        // ...and a frontal frame after the hold satisfies the gate and arms the next pose.
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
    }

    /// Capture `pose`, then drive the re-centre beat so the NEXT pose is armed — the per-pose unit of the new
    /// cadence. Use when chaining captures so each subsequent pose becomes the active target.
    private func captureSlotThenRecentre(_ model: EnrolmentModel, _ clock: TestClock,
                                         _ pipeline: ScriptedPipeline, pose: EnrolmentPose) {
        captureSlot(model, clock, pipeline, pose: pose)
        recentre(model, clock, pipeline)
    }

    /// Fill all ten slots via best-of-window. DIRECTED (item C) + the re-centre beat: the sweep walks
    /// `directedOrder` — at each step exactly the active target accepts — so we fill IN that order.
    /// `captureSlot` is itself re-centre-aware (it drives the re-centre beat first when the model is awaiting
    /// it), so a plain loop both fills the grid and exercises the directed advance and the per-pose re-centre
    /// cadence. (Pushing a non-active pose would be rejected under direction.)
    private func fillAllSlots(_ model: EnrolmentModel, _ clock: TestClock, _ pipeline: ScriptedPipeline) {
        arm(model)
        for pose in EnrolmentModel.directedOrder {
            captureSlot(model, clock, pipeline, pose: pose)
        }
    }
}
