// MyClickTests/CaptureProcessorTests.swift
import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

private struct NoFacePipeline: RecognitionPipeline {
    func detectFaces(in image: CGImage) -> [FaceBox] { [] }
    func embed(face: CGImage) throws -> Embedding { try! Embedding(values: Array(repeating: 0, count: 512)) }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        MatchResult(person: nil, similarity: 0, isMatch: false)
    }
}

/// A pipeline whose `match` is FAKED with a fixed cosine score and a threshold, so the embed -> match
/// keep/obscure decision can be exercised deterministically without a real CoreML embedder or model.
/// Detection still goes through the injected detectors (the still path never calls `pipeline.detectFaces`),
/// so a box is delivered to the engine via a `FakeSecondaryDetector`; `embed` returns a throwaway vector
/// (the crop always succeeds via the square-margin fallback on an in-bounds box) and `match` reports
/// `isMatch = similarity >= threshold` against the FIRST roster person. This isolates the one thing under
/// test — that a match surfaces a KEPT, named face and a non-match surfaces a hidden (obscured) one, and
/// that the keep/obscure verdict flips exactly at the threshold boundary.
private struct MatchingPipeline: RecognitionPipeline {
    /// The cosine score `match` reports for every probe — set above/below/at the threshold per test.
    let similarity: Double
    /// The match threshold; `isMatch` is `similarity >= threshold` (Matcher's own gate is `>=`).
    let threshold: Double

    func detectFaces(in image: CGImage) -> [FaceBox] { [] }   // unused on the still path
    func embed(face: CGImage) throws -> Embedding { try! Embedding(values: Array(repeating: 1, count: 512)) }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        let person = roster.first
        let isMatch = person != nil && similarity >= threshold
        return MatchResult(person: isMatch ? person : nil, similarity: similarity, isMatch: isMatch,
                           bestPerson: person, bestScore: similarity)
    }
}

/// A body detector that returns a fixed set of body rects regardless of the image — lets the head
/// fallback be exercised deterministically without Vision/hardware.
private struct FakeBodyDetector: HumanBodyDetecting {
    let bodies: [CGRect]
    func detectBodies(in image: CGImage) -> [CGRect] { bodies }
}

/// A second face detector that returns a fixed box regardless of the image — stands in for a future
/// CoreML detector (e.g. YuNet) so the dual-engine union seam can be exercised without a real model.
private struct FakeSecondaryDetector: FaceDetecting {
    let boxes: [FaceBox]
    func detectFaces(in image: CGImage) throws -> [FaceBox] { boxes }
}

/// A pipeline whose `embed` ALWAYS throws — stands in for the embedding model being wholly
/// unavailable at runtime (e.g. the CoreML model failed to load, or the Neural Engine refused the
/// request). Detection still runs through the injected detectors, so a box reaches the engine's
/// crop -> embed kernel; the embed throw is caught (`try?`) inside the engine and the face comes back
/// flagged `embedFailed = true`, hidden (fail-closed). With EVERY detected face failing to embed,
/// `CaptureProcessor` trips the whole-capture `recognitionUnavailable` flag (issue #59). `match` is
/// never reached, so its body is unreachable — it returns a no-match for completeness.
private struct EmbedFailurePipeline: RecognitionPipeline {
    func detectFaces(in image: CGImage) -> [FaceBox] { [] }   // unused on the still path
    func embed(face: CGImage) throws -> Embedding { throw EmbedderUnavailableError() }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        MatchResult(person: nil, similarity: 0, isMatch: false)
    }
}

private struct EmbedderUnavailableError: Error {}

private struct TiledDetectorError: Error {}

/// A tiled (first-pass) detector that always throws — stands in for the tiled pass failing at
/// runtime (Vision error, OOM, a bad frame). Lets the still pipeline's fail-closed contract be
/// asserted deterministically without a real Vision/hardware run. The tiled pass is the ONE
/// load-bearing detector: its throw must fail the whole still (return nil), never degrade to an
/// unobscured result.
private struct ThrowingTiledDetector: TiledFaceDetecting {
    func detectFaces(in image: CGImage) throws -> [FaceBox] { throw TiledDetectorError() }
}

final class CaptureProcessorTests: XCTestCase {
    private func solid() -> CGImage {
        let ctx = CGContext(data: nil, width: 50, height: 50, bitsPerComponent: 8, bytesPerRow: 200,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        return ctx.makeImage()!
    }

    func test_returnsReviewItem_holdingOriginal() {
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline())
        let img = solid()
        let item = proc.process(img, roster: [])
        XCTAssertNotNil(item)
        // `original` is optional since issue #40 (a placeholder/failed card may hold none); a freshly
        // processed item always holds it. `process` produces a `.ready` item.
        XCTAssertEqual(item?.status, .ready)
        XCTAssertEqual(item?.original?.width, 50)   // original retained, not pre-obscured
        XCTAssertEqual(item?.faces.count, 0)        // no faces in a solid image
    }

    // MARK: - Fail-closed: tiled-detector throw

    func test_tiledDetectorThrows_failsClosed_returnsNil() {
        // The tiled pass is the ONE load-bearing detector. If it throws, the engine returns nil and
        // `process` must return nil — nothing enters the review tray. The alternative (returning an
        // item with unobscured faces) would leak; this is the core privacy contract under test.
        let proc = CaptureProcessor(detector: ThrowingTiledDetector(), pipeline: NoFacePipeline())
        let item = proc.process(solid(), roster: [])
        XCTAssertNil(item, "a tiled-detector throw must fail closed (nil), never return unobscured faces")
    }

    func test_tiledDetectorThrows_failsClosed_evenWhenSecondaryWouldFindFace() {
        // A fail-soft secondary detector reports a box, so the union WOULD otherwise produce a face.
        // The tiled throw must still dominate: the still fails closed (nil) rather than surfacing the
        // secondary's box. Proves the tiled pass is load-bearing, not bypassable by the additive union.
        let extra = FaceBox(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        let proc = CaptureProcessor(detector: ThrowingTiledDetector(), pipeline: NoFacePipeline(),
                                    secondaryDetectors: [FakeSecondaryDetector(boxes: [extra])])
        let item = proc.process(solid(), roster: [])
        XCTAssertNil(item, "tiled throw fails closed even when a secondary detector would add a box")
    }

    func test_temporalUnion_offByDefault_ignoresLiveBoxes() {
        // A solid image has no detectable faces. With temporal union OFF (default), a recent live
        // box must NOT inject a face into the review item.
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline())
        let liveBox = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)   // normalised
        let item = proc.process(solid(), roster: [], recentLiveBoxes: [liveBox])
        XCTAssertEqual(item?.faces.count, 0, "temporal union must stay off by default")
    }

    func test_temporalUnion_whenEnabled_unionsLiveBoxIntoReview() {
        // With the flag flipped on, a normalised live box is scaled into still coords and surfaces
        // as a (fail-closed, hidden) review face — proving the scaffold plumbs through correctly.
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline(),
                                    temporalUnionEnabled: true)
        let liveBox = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)   // -> (20,20,10,10) in 50x50
        let item = proc.process(solid(), roster: [], recentLiveBoxes: [liveBox])
        XCTAssertEqual(item?.faces.count, 1, "enabled temporal union should add the live box")
        XCTAssertEqual(item?.faces.first?.isHidden, true, "unmatched -> fail-closed hidden")
    }

    // MARK: - Step D: person head fallback

    func test_headFallback_bodyWithNoFace_addsHiddenHeadBox() {
        // A solid image has no detectable faces; a fake body detector reports one person body.
        // The head region must surface as a hidden, blur-only review face (fail-closed).
        let body = CGRect(x: 5, y: 5, width: 30, height: 40)
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline(),
                                    bodyDetector: FakeBodyDetector(bodies: [body]))
        let item = proc.process(solid(), roster: [])
        XCTAssertEqual(item?.faces.count, 1, "the body with no face yields one head fallback box")
        let head = item?.faces.first
        XCTAssertEqual(head?.isHidden, true, "head fallback is blur-only / fail-closed")
        XCTAssertEqual(head?.isMatch, false, "head fallback is never matched")
        // The processor clamps each head box to the image with `.integral.intersection` (FIX 8), so
        // the surfaced rect is the integral form of the raw head region (here fully in-bounds).
        let expected = HeadFallback.headRegion(forBody: body)
            .integral.intersection(CGRect(x: 0, y: 0, width: 50, height: 50))
        XCTAssertEqual(head?.rect, expected)
    }

    func test_headFallback_outOfBoundsBody_clampsHeadBoxInBounds() {
        // A body that extends past the image right/bottom edges would derive a head box that pokes
        // out of bounds. The processor must clamp it to the image (FIX 8), so the surfaced rect sits
        // entirely within the 50x50 frame.
        let body = CGRect(x: 40, y: 45, width: 30, height: 40)   // extends past 50x50 on both axes
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline(),
                                    bodyDetector: FakeBodyDetector(bodies: [body]))
        let item = proc.process(solid(), roster: [])
        XCTAssertEqual(item?.faces.count, 1, "the out-of-bounds body still yields one head box")
        let rect = item!.faces.first!.rect
        XCTAssertGreaterThanOrEqual(rect.minX, 0)
        XCTAssertGreaterThanOrEqual(rect.minY, 0)
        XCTAssertLessThanOrEqual(rect.maxX, 50, "clamped within the image width")
        XCTAssertLessThanOrEqual(rect.maxY, 50, "clamped within the image height")
        XCTAssertFalse(rect.isEmpty, "a clamped-but-non-empty head box is still surfaced")
    }

    func test_headFallback_noBodies_noExtraFaces() {
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline(),
                                    bodyDetector: FakeBodyDetector(bodies: []))
        let item = proc.process(solid(), roster: [])
        XCTAssertEqual(item?.faces.count, 0, "no bodies -> no head fallback boxes")
    }

    func test_headFallback_isOpaqueToTemporalUnion_stillFailSoftDefault() {
        // The DEFAULT processor uses the real Vision body detector, which returns [] on the simulator
        // (fail-soft). A solid image must therefore still produce zero faces by default.
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline())
        let item = proc.process(solid(), roster: [])
        XCTAssertEqual(item?.faces.count, 0, "default real body detector is fail-soft (empty on sim)")
    }

    // MARK: - Step E: second detector (dual engine)

    func test_secondaryDetector_addsBoxPrimaryMissed_asHiddenFace() {
        // A solid image has no detectable faces (primary passes find nothing). A secondary detector
        // reports a box the primary missed — it must surface as a hidden, fail-closed review face,
        // proving the dual-engine union plumbs through and a face evading the primary is still caught.
        let extra = FaceBox(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline(),
                                    secondaryDetectors: [FakeSecondaryDetector(boxes: [extra])])
        let item = proc.process(solid(), roster: [])
        XCTAssertEqual(item?.faces.count, 1, "secondary detector box must be unioned into the review")
        let face = item?.faces.first
        XCTAssertEqual(face?.isHidden, true, "unmatched -> fail-closed hidden")
        XCTAssertEqual(face?.isMatch, false, "secondary box went through embed/match and didn't match")
        XCTAssertEqual(face?.rect, extra.rect, "box surfaces in the original image's coordinates")
    }

    func test_secondaryDetectors_emptyByDefault_behaviourUnchanged() {
        // With no secondary detectors (the default), behaviour is byte-for-byte Vision-only: a solid
        // image still yields zero faces. This guards the seam against being a behaviour change.
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline())
        XCTAssertTrue(proc.secondaryDetectors.isEmpty, "default must be Vision-only (no secondaries)")
        let item = proc.process(solid(), roster: [])
        XCTAssertEqual(item?.faces.count, 0, "no secondary detectors -> identical to before")
    }

    // MARK: - Embed-and-match: recognised KEPT / stranger OBSCURED

    /// A one-person roster. The embedding is a throwaway (the `MatchingPipeline` decides the verdict
    /// from its fixed score, not by actually comparing vectors), so its contents don't matter — only
    /// that the roster has a named person for a match to surface.
    private func roster(name: String) -> [EnrolledPerson] {
        let capture = QualityCapture(pose: "front", embedding: try! Embedding(values: Array(repeating: 1, count: 512)),
                                     score: 1, yaw: 0, pitch: 0)
        return [EnrolledPerson(name: name, captures: [capture])]
    }

    /// A face box the primary passes miss (the solid image has none); a secondary detector reports it so
    /// it reaches the engine's embed -> match kernel. Fully in-bounds of the 50x50 frame, so the
    /// square-margin fallback crop always succeeds and the embed/match path runs.
    private func injectedFaceBox() -> FaceBox {
        FaceBox(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
    }

    func test_recognisedFace_isKept_andSurfacedWithName() {
        // The single detected face matches an enrolled person (score 0.9 over a 0.4 threshold). It must be
        // KEPT (not hidden) and carry the matched person's name for the review caption — the positive
        // recognition path the NoFacePipeline never exercises.
        let pipeline = MatchingPipeline(similarity: 0.9, threshold: 0.4)
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: pipeline,
                                    secondaryDetectors: [FakeSecondaryDetector(boxes: [injectedFaceBox()])])
        let item = proc.process(solid(), roster: roster(name: "Lauren"))
        XCTAssertEqual(item?.faces.count, 1, "the injected face must reach the review item")
        let face = item?.faces.first
        XCTAssertEqual(face?.isMatch, true, "a recognised face is a match")
        XCTAssertEqual(face?.isHidden, false, "a recognised face is KEPT (not obscured)")
        XCTAssertEqual(face?.name, "Lauren", "a recognised face surfaces the matched person's name")
        XCTAssertEqual(item?.keptYoursCount, 1, "the kept-yours count reflects the recognised face")
        XCTAssertEqual(item?.recognitionUnavailable, false, "a successful match is not an embedder outage")
    }

    func test_stranger_isObscured_withNoName() {
        // Same injected face, but the score sits BELOW threshold (0.2 < 0.4) -> no match -> a stranger.
        // It must be OBSCURED (hidden) and carry NO name: a caption is only ever a positive signal of a
        // known person, never hung on a face we don't have consent to remember.
        let pipeline = MatchingPipeline(similarity: 0.2, threshold: 0.4)
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: pipeline,
                                    secondaryDetectors: [FakeSecondaryDetector(boxes: [injectedFaceBox()])])
        let item = proc.process(solid(), roster: roster(name: "Lauren"))
        XCTAssertEqual(item?.faces.count, 1, "the injected face must reach the review item")
        let face = item?.faces.first
        XCTAssertEqual(face?.isMatch, false, "a sub-threshold score is not a match")
        XCTAssertEqual(face?.isHidden, true, "a stranger is OBSCURED (fail-closed hidden)")
        XCTAssertEqual(face?.name, "", "a stranger is never captioned")
        XCTAssertEqual(item?.keptYoursCount, 0, "no recognised face -> nothing kept")
        XCTAssertEqual(item?.hiddenCount, 1, "the stranger is counted as obscured")
        // EVERY face embedded fine (the score was simply below threshold), so this is NOT an outage.
        XCTAssertEqual(item?.recognitionUnavailable, false, "a real stranger is not an embedder outage")
    }

    func test_matchThresholdBoundary_keepsAtOrAbove_obscuresJustBelow() {
        // The keep/obscure verdict turns on the threshold gate (`similarity >= threshold`). Exercise the
        // boundary: a score exactly AT the threshold is KEPT; a hair below is OBSCURED. Proves the still
        // path surfaces the engine's threshold-gated verdict verbatim, not an off-by-one of the comparison.
        let threshold = 0.4
        let box = injectedFaceBox()

        let atThreshold = CaptureProcessor(detector: TiledFaceDetector(),
                                           pipeline: MatchingPipeline(similarity: threshold, threshold: threshold),
                                           secondaryDetectors: [FakeSecondaryDetector(boxes: [box])])
        let kept = atThreshold.process(solid(), roster: roster(name: "Lauren"))?.faces.first
        XCTAssertEqual(kept?.isMatch, true, "a score exactly at the threshold matches (>=)")
        XCTAssertEqual(kept?.isHidden, false, "an at-threshold match is KEPT")

        let belowThreshold = CaptureProcessor(detector: TiledFaceDetector(),
                                              pipeline: MatchingPipeline(similarity: threshold - 0.0001, threshold: threshold),
                                              secondaryDetectors: [FakeSecondaryDetector(boxes: [box])])
        let obscured = belowThreshold.process(solid(), roster: roster(name: "Lauren"))?.faces.first
        XCTAssertEqual(obscured?.isMatch, false, "a score just below the threshold does not match")
        XCTAssertEqual(obscured?.isHidden, true, "a just-below-threshold face is OBSCURED")
    }

    // MARK: - recognitionUnavailable: whole-capture embedder outage (issue #59)

    func test_embedderDown_everyFaceFailsToEmbed_tripsRecognitionUnavailable_andObscuresAll() {
        // The embedding pipeline is wholly down: `embed` throws for every face. A secondary detector
        // injects one in-bounds box so a face reaches the engine's crop -> embed kernel, where the throw
        // is caught and the face comes back `embedFailed = true`. With the ONLY detected face failing to
        // embed, the whole capture is flagged `recognitionUnavailable` — the user's own people would come
        // back blurred, which inverts the promise, so the review screen can show a banner.
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: EmbedFailurePipeline(),
                                    secondaryDetectors: [FakeSecondaryDetector(boxes: [injectedFaceBox()])])
        let item = proc.process(solid(), roster: roster(name: "Lauren"))
        XCTAssertEqual(item?.faces.count, 1, "the injected face must reach the review item even with embed down")
        XCTAssertEqual(item?.recognitionUnavailable, true,
                       "every detected face failed to embed -> whole-capture recognition unavailable")
        // Fail-closed must hold: the one face is obscured, unmatched, and uncaptioned — nothing leaks.
        let face = item?.faces.first
        XCTAssertEqual(face?.isHidden, true, "an un-embeddable face is OBSCURED (fail-closed hidden)")
        XCTAssertEqual(face?.isMatch, false, "an un-embeddable face can never be a match")
        XCTAssertEqual(face?.name, "", "an un-embeddable face is never captioned")
        XCTAssertEqual(item?.keptYoursCount, 0, "an embedder outage keeps nobody")
        XCTAssertEqual(item?.hiddenCount, 1, "the un-embeddable face is counted as obscured")
    }

    func test_embedderDown_multipleFaces_allObscured_andFlagSet() {
        // Two injected boxes, both un-embeddable. EVERY face failing to embed (not just some) is what
        // trips the flag, so assert it holds for more than one face and that ALL of them are obscured.
        let boxA = FaceBox(rect: CGRect(x: 6, y: 6, width: 14, height: 14))
        let boxB = FaceBox(rect: CGRect(x: 28, y: 28, width: 14, height: 14))
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: EmbedFailurePipeline(),
                                    secondaryDetectors: [FakeSecondaryDetector(boxes: [boxA, boxB])])
        let item = proc.process(solid(), roster: roster(name: "Lauren"))
        XCTAssertEqual(item?.faces.count, 2, "both injected faces reach the review item")
        XCTAssertEqual(item?.recognitionUnavailable, true,
                       "ALL detected faces failed to embed -> recognition unavailable")
        XCTAssertTrue(item?.faces.allSatisfy { $0.isHidden } ?? false,
                      "every un-embeddable face is obscured (fail-closed)")
        XCTAssertEqual(item?.keptYoursCount, 0, "nothing kept when the embedder is down")
    }

    func test_noFacesAtAll_isNotAnOutage_recognitionUnavailableStaysFalse() {
        // An empty `recognized` (no faces detected at all) is NOT an embedder outage — there was nothing
        // to embed. The flag is `!recognized.isEmpty && all embedFailed`, so a faceless capture must stay
        // false even when the (would-be) embedder is the failing one. Guards the `!isEmpty` guard.
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: EmbedFailurePipeline())
        let item = proc.process(solid(), roster: roster(name: "Lauren"))
        XCTAssertEqual(item?.faces.count, 0, "a solid image with no injected box has no faces")
        XCTAssertEqual(item?.recognitionUnavailable, false,
                       "no faces is not an outage — there was nothing to embed")
    }

    // MARK: - Rotation passes: tilted-head recall

    func test_defaultRotationAngles_includePlusMinus90_forTiltedHeads() {
        // The default escalation is [30, -30, 90, -90]: the +/-30 pair recovers moderate tilt, the
        // +/-90 pair makes a near-sideways / reclined head appear upright in a rotated pass so the
        // detector locks it. Assert BOTH +90 and -90 are present (and the original +/-30 pair too).
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline())
        XCTAssertTrue(proc.rotationAngles.contains(90), "default must include a +90 pass")
        XCTAssertTrue(proc.rotationAngles.contains(-90), "default must include a -90 pass")
        XCTAssertTrue(proc.rotationAngles.contains(30), "default must keep the +30 pass")
        XCTAssertTrue(proc.rotationAngles.contains(-30), "default must keep the -30 pass")
    }

    func test_rotationUnion_mapsPlusMinus90BoxesBackIntoFrame() {
        // The existing rotation-union behaviour must still hold for the new +/-90 angles: a box detected
        // in the rotated canvas maps back to a valid, in-bounds rect in the original frame (the union
        // step then NMS-merges it). RotatedBoxMapping.unmap is angle-agnostic; exercise it at +/-90 to
        // prove the new passes contribute usable boxes (not the off-frame / empty rects the processor
        // would otherwise drop). A 50x90 frame rotated +/-90 becomes a 90x50 canvas.
        let original = CGSize(width: 50, height: 90)
        let rotated = CGSize(width: 90, height: 50)   // dims swap at +/-90
        let canvasBox = CGRect(x: 30, y: 18, width: 16, height: 16)   // a face found in the rotated canvas
        for angle in [90.0, -90.0] {
            let mapped = RotatedBoxMapping.unmap(canvasBox, degrees: angle,
                                                 originalSize: original, rotatedSize: rotated)
                .integral.intersection(CGRect(origin: .zero, size: original))
            XCTAssertFalse(mapped.isEmpty, "a +/-90 rotated box must map back to a non-empty in-frame rect")
            XCTAssertGreaterThanOrEqual(mapped.minX, 0)
            XCTAssertGreaterThanOrEqual(mapped.minY, 0)
            XCTAssertLessThanOrEqual(mapped.maxX, original.width)
            XCTAssertLessThanOrEqual(mapped.maxY, original.height)
        }
    }
}
