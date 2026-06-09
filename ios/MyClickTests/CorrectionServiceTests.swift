// MyClickTests/CorrectionServiceTests.swift
import XCTest
import CoreGraphics
@testable import MyClick
import RecognitionKit

/// Slice d2: the app-side correction service that turns a tapped, wrongly-obscured face into a
/// quality-gated embedding folded into an existing member's profile (PROTOCOL §4.7). These cover the
/// pure geometry/scoring helpers and the teach -> appendCorrection wiring with injected fakes, so no
/// Vision/CoreML is required.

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

    func test_scoredPose_turnedRightLandsOnRight() {
        // Rear/non-mirrored still: yaw is NOT negated. A clear positive yaw is a RIGHT turn (target +0.40).
        let box = FaceBox(rect: CGRect(x: 80, y: 80, width: 60, height: 60), yaw: 0.40, pitch: 0)
        let r = CorrectionService.scoredPose(box: box, in: solid(), scorer: CaptureQualityScorer())
        XCTAssertEqual(r.pose, "right")
    }

    // MARK: - teach -> appendCorrection wiring

    /// A detector box co-located with the tapped rect so re-detect locks the same face; landmarks present so
    /// alignment uses the eye path.
    private func detectedBox(at rect: CGRect) -> FaceBox {
        FaceBox(rect: rect, yaw: 0, pitch: 0,
                leftEye: CGPoint(x: rect.midX - rect.width * 0.2, y: rect.midY),
                rightEye: CGPoint(x: rect.midX + rect.width * 0.2, y: rect.midY))
    }

    func test_teach_callsAppendCorrection_withSelectedId() {
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        var capturedId: UUID?
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(at: faceRect)),
            appendCorrection: { id, _, _, _, _, _ in capturedId = id })
        let target = UUID()
        let outcome = svc.teach(personID: target, faceRect: faceRect, in: solid())
        XCTAssertEqual(outcome, .taught)
        XCTAssertEqual(capturedId, target, "the embedding is folded into the SELECTED member")
    }

    func test_teach_tooPoorToLearn_whenNoFaceReDetected() {
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(), faceDetector: NoFaceDetector(),
            appendCorrection: { _, _, _, _, _, _ in XCTFail("must not reach the core when re-detect fails") })
        let outcome = svc.teach(personID: UUID(),
                                faceRect: CGRect(x: 80, y: 80, width: 50, height: 50), in: solid())
        XCTAssertEqual(outcome, .tooPoorToLearn)
    }

    func test_teach_tooPoorToLearn_whenDetectorThrows() {
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(), faceDetector: ThrowingDetector(),
            appendCorrection: { _, _, _, _, _, _ in XCTFail("must not reach the core on a detector throw") })
        XCTAssertEqual(svc.teach(personID: UUID(),
                                 faceRect: CGRect(x: 80, y: 80, width: 50, height: 50), in: solid()),
                       .tooPoorToLearn)
    }

    func test_teach_tooPoorToLearn_whenEmbedThrows() {
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        let svc = CorrectionService(
            pipeline: ThrowingEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(at: faceRect)),
            appendCorrection: { _, _, _, _, _, _ in XCTFail("must not reach the core when embed fails") })
        XCTAssertEqual(svc.teach(personID: UUID(), faceRect: faceRect, in: solid()), .tooPoorToLearn)
    }

    func test_teach_surfacesCoreQualityRefusal_asTooPoorToLearn() {
        // The d1 core's gate refusal (CorrectionQualityError) must surface as .tooPoorToLearn, NOT crash and
        // NOT be swallowed.
        let faceRect = CGRect(x: 80, y: 80, width: 50, height: 50)
        let svc = CorrectionService(
            pipeline: StubEmbedPipeline(),
            faceDetector: OneFaceDetector(box: detectedBox(at: faceRect)),
            appendCorrection: { _, _, _, _, _, _ in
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
            faceDetector: OneFaceDetector(box: detectedBox(at: faceRect)),
            appendCorrection: { _, _, _, _, _, _ in throw RosterStore.UnknownPersonError(id: id) })
        XCTAssertEqual(svc.teach(personID: id, faceRect: faceRect, in: solid()), .unknownPerson)
    }
}
