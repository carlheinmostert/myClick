// MyClickTests/CorrectionServiceTests.swift
import XCTest
import CoreGraphics
@testable import MyClick
import RecognitionKit

/// Slice d2: the app-side correction service that turns a tapped, wrongly-obscured face into a
/// quality-gated embedding folded into an existing member's profile (PROTOCOL §4.7 / spec §14). These
/// cover the pure geometry/scoring helpers and the teach -> appendCorrection wiring with injected fakes,
/// so no Vision/CoreML is required. The §14 guardrails are pinned here: the proximity guard (a tap can
/// never teach a neighbour), conservative occlusion inference, the rear-camera yaw convention, honest
/// storage failures, and the teach -> roster-refresh hook.

// MARK: - Test doubles

private struct OneFaceDetector: FaceDetecting {
    let box: FaceBox
    func detectFaces(in image: CGImage) throws -> [FaceBox] { [box] }
}
private struct NoFaceDetector: FaceDetecting {
    func detectFaces(in image: CGImage) throws -> [FaceBox] { [] }
}
private struct ThrowingDetector: FaceDetecting {
    struct Boom: Error {}
    func detectFaces(in image: CGImage) throws -> [FaceBox] { throw Boom() }
}
/// A pipeline whose embed always succeeds (a fixed unit vector). detect/match are unused by the service.
private struct StubEmbedPipeline: RecognitionPipeline {
    func detectFaces(in image: CGImage) throws -> [FaceBox] { [] }
    func embed(face: CGImage) throws -> Embedding {
        var v = [Float](repeating: 0, count: Embedding.dimension); v[0] = 1
        return Embedding(values: v)
    }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        MatchResult(person: nil, similarity: 0, isMatch: false)
    }
}
private struct ThrowingEmbedPipeline: RecognitionPipeline {
    struct Boom: Error {}
    func detectFaces(in image: CGImage) throws -> [FaceBox] { [] }
    func embed(face: CGImage) throws -> Embedding { throw Boom() }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        MatchResult(person: nil, similarity: 0, isMatch: false)
    }
}

final class CorrectionServiceTests: XCTestCase {

    private func solid(_ side: Int = 200) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    // MARK: - contextCrop

    func test_contextCrop_expandsAndClampsToImage() {
        let rect = CGRect(x: 80, y: 80, width: 40, height: 40)
        let crop = CorrectionService.contextCrop(around: rect, imageSize: CGSize(width: 200, height: 200))
        // Expanded by 0.6*40 = 24 each side -> origin 56, size 88, fully inside 200x200.
        XCTAssertEqual(crop, CGRect(x: 56, y: 56, width: 88, height: 88))
    }

    func test_contextCrop_clampsAtImageEdge() {
        let rect = CGRect(x: 0, y: 0, width: 40, height: 40)
        let crop = CorrectionService.contextCrop(around: rect, imageSize: CGSize(width: 200, height: 200))
        // The expanded box would start at -24; intersection with bounds clamps the origin to 0.
        XCTAssertEqual(crop.minX, 0)
        XCTAssertEqual(crop.minY, 0)
        XCTAssertGreaterThan(crop.width, 0)
    }

    // MARK: - Proximity guard rule (confirmsTappedFace / iou — pure, both directions pinned)

    func test_iou_identicalRectsIsOne() {
        let r = CGRect(x: 10, y: 10, width: 50, height: 50)
        XCTAssertEqual(CorrectionService.iou(r, r), 1.0, accuracy: 1e-9)
    }

    func test_iou_disjointRectsIsZero() {
        XCTAssertEqual(CorrectionService.iou(CGRect(x: 0, y: 0, width: 10, height: 10),
                                             CGRect(x: 100, y: 100, width: 10, height: 10)), 0)
    }

    func test_confirmsTappedFace_jitteredSameBoxPasses_viaIoU() {
        // Ordinary detector-to-detector jitter: the re-detected box is the tapped box shifted by a fifth of
        // its size. IoU ~ 0.47 >= 0.3 -> confirmed.
        let tapped = CGRect(x: 80, y: 80, width: 50, height: 50)
        let detected = tapped.offsetBy(dx: 10, dy: 10)
        XCTAssertTrue(CorrectionService.confirmsTappedFace(detected: detected, tapped: tapped))
    }

    func test_confirmsTappedFace_tightBoxInsideLooseBoxPasses_viaMutualCentres() {
        // Tightness robustness: a much tighter re-detected box centred inside a loose tapped rect has IoU
        // 0.16 (< 0.3) on area ratio alone, but it is the SAME face — mutual centre containment confirms.
        let tapped = CGRect(x: 50, y: 50, width: 100, height: 100)
        let detected = CGRect(x: 80, y: 80, width: 40, height: 40)   // concentric, area ratio 0.16
        XCTAssertLessThan(CorrectionService.iou(detected, tapped), CorrectionService.proximityMinIoU)
        XCTAssertTrue(CorrectionService.confirmsTappedFace(detected: detected, tapped: tapped))
    }

    func test_confirmsTappedFace_neighbourRefused_evenWhenItsCentreSitsInsideALargeTappedRect() {
        // One-sided centre containment is NOT enough: a small neighbour box whose centre falls inside a
        // large tapped rect does not contain the tapped rect's centre back, so it is refused (mutual rule).
        let tapped = CGRect(x: 0, y: 0, width: 120, height: 120)     // centre (60, 60)
        let neighbour = CGRect(x: 95, y: 95, width: 30, height: 30)  // centre (110, 110) inside tapped
        XCTAssertTrue(tapped.contains(CGPoint(x: neighbour.midX, y: neighbour.midY)))
        XCTAssertFalse(neighbour.contains(CGPoint(x: tapped.midX, y: tapped.midY)))
        XCTAssertFalse(CorrectionService.confirmsTappedFace(detected: neighbour, tapped: tapped))
    }

    func test_confirmsTappedFace_disjointNeighbourRefused() {
        let tapped = CGRect(x: 80, y: 80, width: 50, height: 50)
        let neighbour = CGRect(x: 140, y: 80, width: 50, height: 50)   // beside, no overlap
        XCTAssertFalse(CorrectionService.confirmsTappedFace(detected: neighbour, tapped: tapped))
    }

    // MARK: - scoredPose (nearest enrolment pose + composite, never the smile cell)

    func test_scoredPose_frontalLandsOnStraight() {
        let box = FaceBox(rect: CGRect(x: 80, y: 80, width: 60, height: 60), yaw: 0, pitch: 0)
        let result = CorrectionService.scoredPose(box: box, in: solid(), scorer: CaptureQualityScorer())
        XCTAssertEqual(result.pose, "straight", "a frontal correction lands on the canonical frontal cell")
        XCTAssertEqual(result.yaw, 0, "the RAW yaw is stored")
        XCTAssertEqual(result.pitch, 0, "the RAW pitch is stored")
    }

    func test_scoredPose_neverChoosesSmile() {
        // .smile shares .straight's frontal target; the service must exclude it so a frontal correction is a
        // "straight", not a "smile" (we never verify a smile here).
        for yaw in stride(from: -0.5, through: 0.5, by: 0.1) {
            for pitch in stride(from: -0.4, through: 0.4, by: 0.1) {
                let box = FaceBox(rect: CGRect(x: 80, y: 80, width: 60, height: 60), yaw: yaw, pitch: pitch)
                let r = CorrectionService.scoredPose(box: box, in: solid(), scorer: CaptureQualityScorer())
                XCTAssertNotEqual(r.pose, "smile")
            }
        }
    }

    func test_scoredPose_rearStill_positiveRawYaw_labelsLeft() {
        // YAW SIGN (review finding 7): Mode A stills are REAR-camera, and the enrolment convention for the
        // rear camera is y = -yaw (EnrolmentModel.matches). A physically LEFT-turned face on the rear camera
        // reports POSITIVE raw Vision yaw, and an enrolment sweep banks that look as `.left` (target -0.40
        // in transformed space) — so the correction must label it `.left` too, or a left-profile correction
        // would land in the `.right` cell and poison the grid.
        let box = FaceBox(rect: CGRect(x: 80, y: 80, width: 60, height: 60), yaw: 0.40, pitch: 0)
        let r = CorrectionService.scoredPose(box: box, in: solid(), scorer: CaptureQualityScorer())
        XCTAssertEqual(r.pose, "left", "rear still, raw yaw +0.40 -> transformed -0.40 -> the LEFT cell")
        XCTAssertEqual(r.yaw, 0.40, "the RAW yaw is stored unchanged (the transform is label/score only)")
    }

    func test_scoredPose_rearStill_negativeRawYaw_labelsRight() {
        // The mirror direction of the same convention: raw -0.40 -> transformed +0.40 -> the RIGHT cell.
        let box = FaceBox(rect: CGRect(x: 80, y: 80, width: 60, height: 60), yaw: -0.40, pitch: 0)
        let r = CorrectionService.scoredPose(box: box, in: solid(), scorer: CaptureQualityScorer())
        XCTAssertEqual(r.pose, "right")
        XCTAssertEqual(r.yaw, -0.40)
    }

    // MARK: - teach -> appendCorrection wiring

    /// The service hands the DETECTOR a context CROP, and maps returned boxes back to full-image coords by
    /// adding the crop's origin — so a fake detector must speak CROP-LOCAL coordinates. This converts a
    /// full-image rect into the crop-local rect the fake should return, for a given tapped rect.
    private func cropLocal(_ rect: CGRect, tapped: CGRect,
                           imageSize: CGSize = CGSize(width: 200, height: 200)) -> CGRect {
        let origin = CorrectionService.contextCrop(around: tapped, imageSize: imageSize).origin
        return rect.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    /// A detector box (crop-local) that maps back exactly onto `fullImageRect`, so re-detect locks +
    /// CONFIRMS the tapped face; landmarks present so alignment uses the eye path.
    private func detectedBox(atFullImage fullImageRect: CGRect, tapped: CGRect) -> FaceBox {
        let rect = cropLocal(fullImageRect, tapped: tapped)
        return FaceBox(rect: rect, yaw: 0, pitch: 0,
                       leftEye: CGPoint(x: rect.midX - rect.width * 0.2, y: rect.midY),
                       rightEye: CGPoint(x: rect.midX + rect.width * 0.2, y: rect.midY))
    }

    /// Same box, but WITHOUT eye landmarks: alignment falls back to the square-margin path, so the
    /// conservative occlusion inference must store the capture eyes-occluded.
    private func landmarklessBox(atFullImage fullImageRect: CGRect, tapped: CGRect) -> FaceBox {
        FaceBox(rect: cropLocal(fullImageRect, tapped: tapped), yaw: 0, pitch: 0)
    }

    /// A confirming box (maps onto the tapped rect, landmarks present) carrying an explicit ROLL, for the
    /// #292 roll-guard tests. Frontal yaw/pitch so the ONLY thing under test is the roll.
    private func rolledBox(roll: Double, atFullImage fullImageRect: CGRect, tapped: CGRect) -> FaceBox {
        let rect = cropLocal(fullImageRect, tapped: tapped)
        return FaceBox(rect: rect, yaw: 0, pitch: 0, roll: roll,
                       leftEye: CGPoint(x: rect.midX - rect.width * 0.2, y: rect.midY),
                       rightEye: CGPoint(x: rect.midX + rect.width * 0.2, y: rect.midY))
    }

    func test_teach_callsAppendCorrection_withSelectedId() {
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        var capturedId: UUID?
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { id, _ in capturedId = id; return UUID() })
        let target = UUID()
        let outcome = svc.teach(personID: target, faceRect: faceRect, in: solid())
        XCTAssertEqual(outcome, .taught)
        XCTAssertEqual(capturedId, target, "the embedding is folded into the SELECTED member")
    }

    // MARK: Proximity guard (spec §14: a tap can never teach a neighbour)

    func test_teach_refusesNeighbour_asFaceNotConfirmed() {
        // THE finding-2 scenario: the tapped face fails re-detection but a NEIGHBOUR sits in the context
        // crop. The nearest-box pick locks the neighbour — the proximity guard must refuse it, teach
        // nothing, and report .faceNotConfirmed (so the caller un-blurs nothing).
        let tapped = CGRect(x: 30, y: 80, width: 50, height: 50)
        // A disjoint neighbour in FULL-IMAGE coords (it crept into the context crop, but does not overlap).
        let neighbour = detectedBox(atFullImage: CGRect(x: 110, y: 80, width: 50, height: 50), tapped: tapped)
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: neighbour),
            appendCorrection: { _, _ in XCTFail("the neighbour must NEVER be taught from this tap"); return nil })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: tapped, in: solid()), .faceNotConfirmed)
    }

    func test_teach_confirmsJitteredRedetection_andTeaches() {
        // The confirm path: the re-detected box is the tapped face with ordinary detector jitter — it
        // substantially overlaps, so the teach goes through.
        let tapped = CGRect(x: 80, y: 80, width: 50, height: 50)
        let jittered = detectedBox(atFullImage: tapped.offsetBy(dx: 8, dy: -6), tapped: tapped)
        var taught = false
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: jittered),
            appendCorrection: { _, _ in taught = true; return UUID() })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: tapped, in: solid()), .taught)
        XCTAssertTrue(taught)
    }

    func test_teach_faceNotConfirmed_whenNoFaceReDetected() {
        // No re-detection at all: the indicated face is unconfirmed (spec §14) — refused with the honest
        // outcome, and nothing reaches the core.
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(), faceDetector: NoFaceDetector(),
            appendCorrection: { _, _ in XCTFail("must not reach the core when re-detect fails"); return nil })
        let outcome = svc.teach(personID: UUID(),
                                faceRect: CGRect(x: 80, y: 80, width: 50, height: 50), in: solid())
        XCTAssertEqual(outcome, .faceNotConfirmed)
    }

    func test_teach_faceNotConfirmed_whenDetectorThrows() {
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(), faceDetector: ThrowingDetector(),
            appendCorrection: { _, _ in XCTFail("must not reach the core on a detector throw"); return nil })
        XCTAssertEqual(svc.teach(personID: UUID(),
                                 faceRect: CGRect(x: 80, y: 80, width: 50, height: 50), in: solid()),
                       .faceNotConfirmed)
    }

    // MARK: Roll guard (issue #292: a lying-down / head-on-shoulder face must not be TAUGHT)

    func test_teach_refusesExtremeRoll_asRollRejected_neverReachesCore() {
        // THE #292 device scenario: a confirmed face that is rolled ~90 degrees (lying down). Pose is
        // classified on yaw/pitch only, so this frontal-reading horizontal face would otherwise be filed into
        // a pitch cell. The roll guard must refuse it BEFORE the core — typed, loud — and the core (and any
        // sidecar/refresh hook) must never be touched.
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: rolledBox(roll: 1.5, atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in XCTFail("a lying-down face must NEVER be taught (#292)"); return nil })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .rollRejected)
    }

    func test_teach_acceptsMildRoll_teachesNormally() {
        // A gentle head-tilt within the ceiling is a fine template — the eye-line alignment levels it for the
        // embedding — so the teach goes through exactly as an untilted face would.
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        var taught = false
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: rolledBox(roll: 0.2, atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in taught = true; return UUID() })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .taught)
        XCTAssertTrue(taught, "a gently-tilted face teaches normally")
    }

    func test_teach_rollBoundary_atCeilingTeaches_justBeyondRejected() {
        // The boundary, against the SHARED ceiling: a tilt exactly at `maxAcceptableRoll` still teaches; a
        // tilt just beyond it is refused. Pins both paths to the one tunable.
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        let ceiling = EnrolmentModel.maxAcceptableRoll
        let atCeiling = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: rolledBox(roll: ceiling, atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in UUID() })
        XCTAssertEqual(atCeiling.teach(personID: UUID(), faceRect: faceRect, in: solid()), .taught,
                       "a tilt exactly at the ceiling still teaches")
        let pastCeiling = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: rolledBox(roll: ceiling + 0.05, atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in XCTFail("a tilt past the ceiling must be refused"); return nil })
        XCTAssertEqual(pastCeiling.teach(personID: UUID(), faceRect: faceRect, in: solid()), .rollRejected,
                       "a tilt just past the ceiling is refused")
    }

    func test_teach_rollRejected_storesNoSidecar_andDoesNotFireRefreshHook() {
        // A roll-refused teach is a clean no-write: no sidecar, no roster-refresh (nothing landed). Consistent
        // with the other refusal paths.
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        var fired = 0
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: rolledBox(roll: 1.5, atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in XCTFail("must not reach the core"); return nil },
            persistSidecar: { _, _, _ in XCTFail("a roll-refused teach must store no sidecar") },
            onTaught: { fired += 1 })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .rollRejected)
        XCTAssertEqual(fired, 0, "the refresh hook fires only when the roster actually changed")
    }

    // MARK: Occlusion inference + seam threading (spec §14: conservative, tighten-only)

    func test_teach_eyeAlignedCrop_storesOccludesEyesFalse_andVariantNil() {
        // Eye landmarks present -> the eye-alignment path ran -> NOT inferred occluded. And variant is
        // ALWAYS nil at teach time (eyewear variants are user-declared at enrolment, never inferred).
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        var captured: CorrectionService.CorrectedCapture?
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, capture in captured = capture; return UUID() })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .taught)
        XCTAssertEqual(captured?.occludesEyes, false, "eye alignment possible -> not occluded")
        XCTAssertNil(captured?.variant, "variant is never inferred from a correction")
    }

    func test_teach_landmarklessCrop_storesOccludesEyesTrue() {
        // No eye landmarks -> FaceAlignment fell back from its eye path -> stored eyes-occluded
        // (conservative: only ever TIGHTENS the capture's matching bar — the sunglasses tier).
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        var captured: CorrectionService.CorrectedCapture?
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: landmarklessBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, capture in captured = capture; return UUID() })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .taught)
        XCTAssertEqual(captured?.occludesEyes, true,
                       "eye alignment NOT possible -> conservatively stored eyes-occluded")
    }

    // MARK: Honest failure mapping (spec §14: storage is storage, never "too blurry")

    func test_teach_tooPoorToLearn_whenEmbedThrows() {
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        let svc = CorrectionService(
            pipeline: ThrowingEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in XCTFail("must not reach the core when embed fails"); return nil })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .tooPoorToLearn)
    }

    func test_teach_surfacesCoreQualityRefusal_asTooPoorToLearn() {
        // The d1 core's gate refusal (CorrectionQualityError) must surface as .tooPoorToLearn, NOT crash and
        // NOT be swallowed.
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in
                throw RosterStore.CorrectionQualityError(score: 0.1, gate: 0.5)
            })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .tooPoorToLearn)
    }

    func test_teach_surfacesUnknownPerson_asUnknownPerson() {
        // The never-mint guard (UnknownPersonError) must surface as .unknownPerson — fail-loud, not a crash.
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        let id = UUID()
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in throw RosterStore.UnknownPersonError(id: id) })
        XCTAssertEqual(svc.teach(personID: id, faceRect: faceRect, in: solid()), .unknownPerson)
    }

    func test_teach_surfacesWriteFailure_asStorageFailed_neverAsTooPoor() {
        // HONEST FAILURE (review finding 14): any non-quality, non-identity throw from the core is a WRITE
        // failure and must surface as .storageFailed — never dressed up as "too blurry".
        struct DiskFull: Error {}
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in throw DiskFull() })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .storageFailed)
    }

    // MARK: Sidecar on successful teach only (ADR-0007 / PROTOCOL §4.8)

    func test_teach_persistsSidecar_onTaught_keyedBySurvivingCaptureId() {
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        let survivingID = UUID()
        var sidecarID: UUID?
        var sidecarBytes = 0
        var sidecarRect: CGRect?
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in survivingID },
            persistSidecar: { jpeg, id, rect in sidecarID = id; sidecarBytes = jpeg.count; sidecarRect = rect })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .taught)
        XCTAssertEqual(sidecarID, survivingID,
                       "the sidecar is keyed by the id the core says actually landed")
        XCTAssertGreaterThan(sidecarBytes, 0, "the sidecar carries real JPEG bytes")
        XCTAssertNotNil(sidecarRect,
                        "the taught sidecar is the masked context crop + matcherRect (10-B)")
    }

    func test_teach_sidecarIsTheMaskedContextCrop_aroundTheConfirmedFace() throws {
        // The persisted image is the CONTEXT crop around the confirmed face from the original still —
        // blurred outside the face's expanded box BEFORE persistence (PROTOCOL §4.8 as amended
        // 2026-06-11) — with the matcher rect sitting inside it. A patterned original makes the blur
        // measurable; the matcher-crop centre must stay identical to the unmasked original.
        let faceRect = CGRect(x: 150, y: 150, width: 80, height: 80)
        var sidecarJPEG: Data?
        var sidecarRect: CGRect?
        // The fake detector speaks CROP-LOCAL coords for THIS 400px image (the shared helper assumes
        // the default 200px canvas, whose clamping differs).
        let cropOrigin = CorrectionService.contextCrop(
            around: faceRect, imageSize: CGSize(width: 400, height: 400)).origin
        let local = faceRect.offsetBy(dx: -cropOrigin.x, dy: -cropOrigin.y)
        let box = FaceBox(rect: local, yaw: 0, pitch: 0,
                          leftEye: CGPoint(x: local.midX - local.width * 0.2, y: local.midY),
                          rightEye: CGPoint(x: local.midX + local.width * 0.2, y: local.midY))
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: box),
            appendCorrection: { _, _ in UUID() },
            persistSidecar: { jpeg, _, rect in sidecarJPEG = jpeg; sidecarRect = rect })
        let original = checkerboard(400)
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: original), .taught)

        let stored = try ImageCodec.decode(try XCTUnwrap(sidecarJPEG))
        let rect = try XCTUnwrap(sidecarRect)

        // The stored image is the context crop (wider than the face), and the rect sits inside it.
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 400)
        let expectedContext = SubjectMaskGeometry.contextRect(
            faceBox: faceRect, margin: EnrolmentModel.reviewContextMargin, within: bounds)
        XCTAssertEqual(CGFloat(stored.width), expectedContext.width)
        XCTAssertEqual(CGFloat(stored.height), expectedContext.height)
        XCTAssertTrue(CGRect(x: 0, y: 0, width: stored.width, height: stored.height).contains(rect))

        // Masked outside (a context corner is altered), sharp inside (the matcher-crop centre is not).
        // JPEG at 0.8 quality wobbles pixels a little, so "sharp" tolerates the codec and "blurred"
        // demands far more than codec noise.
        let unmasked = try XCTUnwrap(original.cropping(to: expectedContext))
        XCTAssertLessThanOrEqual(
            pixelDelta(stored, unmasked, x: Int(rect.midX), y: Int(rect.midY)), 12,
            "the matcher-crop region stays sharp (codec noise only)")
        XCTAssertGreaterThan(pixelDelta(stored, unmasked, x: 4, y: 4), 40,
                             "the context's corner is blurred before persistence")
    }

    /// A high-contrast checkerboard so the subject mask's blur is measurable.
    private func checkerboard(_ side: Int, cell: Int = 8) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for y in stride(from: 0, to: side, by: cell) {
            for x in stride(from: 0, to: side, by: cell) {
                let on = ((x / cell) + (y / cell)) % 2 == 0
                ctx.setFillColor(red: on ? 0.95 : 0.05, green: on ? 0.95 : 0.05,
                                 blue: on ? 0.95 : 0.05, alpha: 1)
                ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
            }
        }
        return ctx.makeImage()!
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

    func test_teach_doesNotPersistSidecar_whenBudgetEvictedTheCorrection() {
        // The core returns nil: the correction cleared every gate but the §4.4 budget evicted it on the
        // way in (its cell already holds a stronger capture). Nothing landed -> nothing is stored.
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in nil },
            persistSidecar: { _, _, _ in XCTFail("an evicted correction must store no sidecar") })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .taught)
    }

    func test_teach_doesNotPersistSidecar_onRefusalOrFailure() {
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        struct Boom: Error {}
        let failNote = "a refused/failed teach must store no sidecar"
        // Quality refusal:
        let refused = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in throw RosterStore.CorrectionQualityError(score: 0.1, gate: 0.5) },
            persistSidecar: { _, _, _ in XCTFail(failNote) })
        _ = refused.teach(personID: UUID(), faceRect: faceRect, in: solid())
        // Storage failure:
        let failed = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in throw Boom() },
            persistSidecar: { _, _, _ in XCTFail(failNote) })
        _ = failed.teach(personID: UUID(), faceRect: faceRect, in: solid())
        // Unconfirmed face (never reaches the core at all):
        let unconfirmed = CorrectionService(
            pipeline: StubEmbedPipeline(), faceDetector: NoFaceDetector(),
            appendCorrection: { _, _ in nil },
            persistSidecar: { _, _, _ in XCTFail(failNote) })
        _ = unconfirmed.teach(personID: UUID(), faceRect: faceRect, in: solid())
    }

    // MARK: Roster-refresh hook (spec §14 / finding 9)

    func test_teach_firesOnTaughtHook_onSuccessOnly() {
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        var fired = 0
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in UUID() },
            onTaught: { fired += 1 })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .taught)
        XCTAssertEqual(fired, 1, "a successful teach fires the refresh hook exactly once")
    }

    func test_teach_doesNotFireOnTaughtHook_onRefusalOrFailure() {
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        struct Boom: Error {}
        var fired = 0
        // Quality refusal:
        let refused = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in throw RosterStore.CorrectionQualityError(score: 0.1, gate: 0.5) },
            onTaught: { fired += 1 })
        _ = refused.teach(personID: UUID(), faceRect: faceRect, in: solid())
        // Storage failure:
        let failed = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(atFullImage: faceRect, tapped: faceRect)),
            appendCorrection: { _, _ in throw Boom() },
            onTaught: { fired += 1 })
        _ = failed.teach(personID: UUID(), faceRect: faceRect, in: solid())
        // Unconfirmed face:
        let unconfirmed = CorrectionService(
            pipeline: StubEmbedPipeline(), faceDetector: NoFaceDetector(),
            appendCorrection: { _, _ in nil },
            onTaught: { fired += 1 })
        _ = unconfirmed.teach(personID: UUID(), faceRect: faceRect, in: solid())
        XCTAssertEqual(fired, 0, "the refresh hook fires only when the roster actually changed")
    }
}
