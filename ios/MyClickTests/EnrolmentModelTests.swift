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
        XCTAssertFalse(EnrolmentModel.isComplete(filledCount: 5))
        XCTAssertTrue(EnrolmentModel.isComplete(filledCount: 6))
    }

    func test_allSixPosesExist() {
        XCTAssertEqual(EnrolmentModel.allPoses.count, 6)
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

    // MARK: - Harvest fills slots + reaches review

    func test_harvest_qualifyingFramesFillTheMatchingSlot() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        // Two qualifying straight frames (the light stability streak requires >= 2) fill the straight slot.
        pushFrame(model, pipeline, face: face(for: .straight))
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        XCTAssertNotNil(model.thumbnails[.straight], "two qualifying straight frames fill the straight slot")
        XCTAssertNotNil(model.review(for: .straight), "the filled slot keeps a wider review snapshot")
        XCTAssertNotNil(model.captureScore(for: .straight), "the filled slot stores its composite score")
        XCTAssertGreaterThanOrEqual(model.captureScore(for: .straight) ?? -1,
                                    EnrolmentModel.defaultCaptureThreshold,
                                    "a captured slot's score is at or above the capture threshold")
    }

    func test_harvest_singleFlukeFrameDoesNotFillASlot() {
        // The light stability streak (>= 2) means one lone qualifying frame must not fill a slot.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))   // exactly one
        drainMain()
        XCTAssertNil(model.thumbnails[.straight], "one fluke qualifying frame does not fill a slot")
    }

    func test_harvest_sixLooksReachReviewAndMakeAFinishedPerson() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        fillAllSlots(model, pipeline)
        XCTAssertEqual(model.thumbnails.count, 6, "all six slots fill")
        XCTAssertEqual(model.phase, .review, "filling all six slots enters review")
        let finished = model.finishedPerson()
        XCTAssertNotNil(finished, "six filled slots make a finished person")
        XCTAssertEqual(finished?.captures.count, 6)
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

    // MARK: - Targeted recapture

    func test_recapture_dropsOneSlotAndRefillsOnlyThatOne() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        fillAllSlots(model, pipeline)
        XCTAssertEqual(model.phase, .review)

        model.recapture(.left)
        drainMain()
        XCTAssertNil(model.thumbnails[.left], "recapture clears the redone slot")
        XCTAssertNotNil(model.thumbnails[.straight], "the other five slots are untouched")
        XCTAssertEqual(model.phase, .recapturing(.left), "recapture hunts for only the redone look")

        // A non-matching look during recapture must NOT fill anything (only the redone look is wanted).
        pushFrame(model, pipeline, face: face(for: .right))
        pushFrame(model, pipeline, face: face(for: .right))
        drainMain()
        XCTAssertNil(model.thumbnails[.left], "a non-matching look does not refill the redone slot")
        XCTAssertEqual(model.phase, .recapturing(.left), "still hunting the redone look")

        // The redone look refills the slot and returns to review.
        pushFrame(model, pipeline, face: face(for: .left))
        pushFrame(model, pipeline, face: face(for: .left))
        drainMain()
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
        // Start with a blocking threshold, push qualifying frames (no fill), then lower the threshold live
        // WITHOUT re-arming and push again: the slot now fills, proving the camera-queue loop reads the
        // live value each frame rather than a value snapshotted at arm time.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        model.setCaptureThreshold(1.01)
        arm(model)
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .straight)) }
        drainMain()
        XCTAssertNil(model.thumbnails[.straight], "high threshold blocks the fill")

        model.setCaptureThreshold(0.0)   // live lower; no re-arm
        for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: .straight)) }
        drainMain()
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
        let model = EnrolmentModel(pipeline: pipeline)
        let id = model.personID
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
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
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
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
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        model.name = "   "
        XCTAssertNil(model.currentPerson(), "a blank name yields no savable person even with captures")
    }

    func test_currentPerson_completeSetCarriesAllSixOrdered() {
        // The completeness path via currentPerson: all six filled -> six captures in canonical pose order.
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        fillAllSlots(model, pipeline)
        let person = model.currentPerson()
        XCTAssertEqual(person?.captures.count, 6, "a complete set is savable via currentPerson")
        XCTAssertEqual(person?.captures.map(\.pose),
                       EnrolmentModel.allPoses.map(\.name),
                       "captures are in canonical pose order")
    }

    // MARK: - beginNextPerson (Next: keep armed, fresh id, cleared slots)

    func test_beginNextPerson_keepsArmedClearsSlotsAndMintsNewId() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        fillAllSlots(model, pipeline)
        XCTAssertEqual(model.thumbnails.count, 6)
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
        let model = EnrolmentModel(pipeline: pipeline)
        fillAllSlots(model, pipeline)
        model.beginNextPerson()
        drainMain()
        // No arm() call here — capture must already be live.
        pushFrame(model, pipeline, face: face(for: .straight))
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        XCTAssertNotNil(model.thumbnails[.straight],
                        "the next person's slots fill from the still-armed loop, no re-Start")
    }

    // MARK: - Confirm / finished person

    func test_finishedPerson_recaptureReusesExistingId() {
        let id = UUID()
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline, existingID: id, name: "Annie")
        fillAllSlots(model, pipeline)
        let finished = model.finishedPerson()
        XCTAssertEqual(finished?.id, id, "recapture's finished person keeps the original id")
        XCTAssertEqual(finished?.name, "Annie")
        XCTAssertEqual(finished?.captures.count, 6)
    }

    func test_finishedPerson_nilWhenIncomplete() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        arm(model)
        pushFrame(model, pipeline, face: face(for: .straight))
        pushFrame(model, pipeline, face: face(for: .straight))
        drainMain()
        XCTAssertEqual(model.thumbnails.count, 1)
        XCTAssertNil(model.finishedPerson(), "one filled slot is not a finished person")
    }

    func test_finishedPerson_nilWhenNameBlank() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        fillAllSlots(model, pipeline)
        model.name = "   "
        XCTAssertNil(model.finishedPerson(), "a blank name yields no finished person")
    }

    // MARK: - ADR-0004 in-memory zeroing

    func test_zeroAllSnapshots_clearsThumbnailsAndReviews() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        fillAllSlots(model, pipeline)
        XCTAssertFalse(model.thumbnails.isEmpty)
        model.zeroAllSnapshots()
        drainMain()
        XCTAssertTrue(model.thumbnails.isEmpty, "ADR-0004: zeroAllSnapshots clears the thumbnails")
        XCTAssertNil(model.review(for: .straight), "ADR-0004: the wider review snapshots are zeroed too")
    }

    func test_reset_zeroesSnapshotsAndDisarms() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        fillAllSlots(model, pipeline)
        model.reset()
        drainMain()
        XCTAssertTrue(model.thumbnails.isEmpty, "reset zeroes the slots")
        XCTAssertEqual(model.phase, .harvesting, "reset returns to harvesting")
        XCTAssertFalse(model.isCapturing, "reset disarms capture (a fresh person re-arms via Start)")
    }

    func test_stop_zeroesSnapshots() {
        let pipeline = ScriptedPipeline(nextFace: nil)
        let model = EnrolmentModel(pipeline: pipeline)
        fillAllSlots(model, pipeline)
        model.stop()
        drainMain()
        XCTAssertTrue(model.thumbnails.isEmpty, "ADR-0004: leaving (stop) zeroes any un-confirmed slots")
        XCTAssertNil(model.review(for: .down), "ADR-0004: the wider review snapshots are zeroed on stop")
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
            return Embedding(values: v)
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
            return Embedding(values: v)
        }
        func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
            MatchResult(person: nil, similarity: 0, isMatch: false)
        }
    }

    /// A 200x200 frame with a high-contrast checkerboard so `CaptureQualityScorer.sharpness` reads high and
    /// `meanLuminance` is mid-bright — the image sub-signals needed for the composite to clear the capture
    /// threshold for an on-target pose. (The Simulator has no real face feed; this drives the scorer math
    /// directly through the model.)
    private func qualityFrame(_ side: Int = 200) -> CGImage {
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
        return ctx.makeImage()!
    }

    /// A small, dark, featureless frame: low luminance + (with a tiny face) low face fraction, so the
    /// composite stays below the capture threshold. Used to prove sub-threshold frames are skipped.
    private func darkFrame(_ side: Int = 40) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.02, green: 0.02, blue: 0.02, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// Drain pending `DispatchQueue.main.async` work so assertions see the published mirrors.
    private func drainMain() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }

    /// Arm the model the way the UI does: pick the front camera and tap Start.
    private func arm(_ model: EnrolmentModel) {
        model.selectCamera(.myself)
        model.start()
    }

    /// Push one live frame through the delegate with the given detected face. The default camera is front.
    private func pushFrame(_ model: EnrolmentModel, _ pipeline: ScriptedPipeline, face: FaceBox?) {
        pipeline.nextFace = face
        model.cameraSession(model.camera, didOutput: qualityFrame())
    }

    /// A front-camera face whose yaw/pitch satisfies `pose` (front: y == yaw, p == -pitch), with a box
    /// large enough (relative to the 200px frame) that the face-fraction term keeps imageQuality up. The
    /// values are comfortably past each pose threshold so `matches` classifies the look cleanly.
    private func face(for pose: EnrolmentPose) -> FaceBox {
        let rect = CGRect(x: 40, y: 40, width: 100, height: 100)   // 0.5 of the 200px frame width
        switch pose {
        case .straight: return FaceBox(rect: rect, yaw: 0, pitch: 0, roll: 0)
        case .smile:    return FaceBox(rect: rect, yaw: 0, pitch: 0, roll: 0, smile: 0.9)
        case .left:     return FaceBox(rect: rect, yaw: -0.6, pitch: 0, roll: 0)
        case .right:    return FaceBox(rect: rect, yaw: 0.6, pitch: 0, roll: 0)
        case .up:       return FaceBox(rect: rect, yaw: 0, pitch: -0.5, roll: 0)
        case .down:     return FaceBox(rect: rect, yaw: 0, pitch: 0.5, roll: 0)
        }
    }

    /// Fill all six slots by pushing the stability-streak count of qualifying frames per look, in
    /// canonical order. Straight fills before smile (both are frontal; first-fit in canonical order).
    private func fillAllSlots(_ model: EnrolmentModel, _ pipeline: ScriptedPipeline) {
        arm(model)
        for pose in EnrolmentModel.allPoses {
            // Push a few qualifying frames so the >=2 stability streak is met for each slot.
            for _ in 0..<3 { pushFrame(model, pipeline, face: face(for: pose)) }
            drainMain()
        }
    }
}
