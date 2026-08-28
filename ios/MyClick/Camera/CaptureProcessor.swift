// MyClick/Camera/CaptureProcessor.swift
import Foundation
import CoreGraphics
import RecognitionKit

/// The rigorous, NON-real-time shutter pipeline (spec sections 4-5). Delegates ALL detection and the
/// per-face embed -> match decision to the shared `RecognitionEngine` (the one place the detect/crop/
/// embed/match kernel lives), then layers on the app-only concerns: the person-segmentation head
/// fallback and the `ReviewItem` (original + per-face decisions). Obscuring is deferred to the review
/// tray's render step.
///
/// What the engine runs for us (`recognizeStill`, the THOROUGH path):
///  - Tiled detection (full + overlapping tiles) via `TiledFaceDetector` (step A).
///  - Rotation passes: the base `FaceDetector` on a few in-plane rotations of the FULL frame, boxes
///    mapped back to original coords (step C). Catches tilted / sideways heads.
///  - Temporal/burst union scaffold: recent live-preview boxes can be unioned in — gated OFF behind
///    `temporalUnionEnabled`; see `process(_:roster:recentLiveBoxes:)` for the coordinate caveat.
///  - Second detector / dual engine (step E): each injected `FaceDetecting` runs on the upright
///    full-res frame and its boxes are unioned in before the final NMS. Defaults to none, so behaviour
///    is Vision-only until a model is dropped in. A failed secondary pass contributes nothing
///    (fail-soft) — it can only ever ADD blur, never remove it.
///  - One non-max-suppression pass de-duplicates all candidate boxes, then per merged face:
///    embed -> match -> keep/hide.
///
/// What stays HERE (app-only):
///  - Person-segmentation head fallback (step D): one extra full-frame Vision human-body pass; any
///    body whose head region has no confirmed face gets that head blurred (fail-closed).
///  - `ReviewItem` assembly: the original frame plus the per-face `ReviewFace` decisions.
///
/// Fail-closed: the engine returns nil (detection failed) -> `process` returns nil (nothing enters the
/// tray). A face that can't be embedded is marked hidden by the engine. Extra candidate boxes only
/// ever cause MORE blur (safe), never less.
struct CaptureProcessor {
    /// The recall-maximising tiled first pass. Typed as the `TiledFaceDetecting` protocol (not the
    /// concrete `TiledFaceDetector`) purely as a test-injection seam: it lets a test substitute a
    /// throwing double to assert the fail-closed contract (a tiled-pass throw -> the engine returns
    /// nil -> `process` returns nil, nothing enters the review tray). Production is unchanged — the
    /// default below is the real `TiledFaceDetector()`, so every existing call site composes the
    /// identical engine.
    let detector: any TiledFaceDetecting
    /// Base (single-pass, full-frame) detector used for the rotation passes. Distinct from the tiled
    /// detector: rotations run on the full frame only, NOT cross-multiplied with tiling (spec 7).
    let baseDetector: FaceDetector
    let pipeline: RecognitionPipeline
    /// Human-body detector for the head fallback (step D). One extra full-frame Vision pass; injected
    /// so tests use a fake. Fail-soft: a failed body pass returns [] and the capture proceeds on
    /// faces alone (the body lever is additive recall, not load-bearing for a single detected face).
    let bodyDetector: HumanBodyDetecting

    /// In-plane rotations (degrees, CCW on-screen) for the rotation passes, in addition to the
    /// upright (0deg) tiled pass. Tunable. Default is the spec's escalation `[30, -30, 90, -90]`: the
    /// +/-30 pair recovers moderately tilted heads, and the +/-90 pair makes a near-sideways / reclined
    /// head appear upright in a rotated pass so the detector locks it (a ~90deg-tilted head is otherwise
    /// missed). Each angle is a FULL-frame Vision pass — NOT cross-multiplied with tiling (spec 7) — so
    /// the +/-90 pair adds exactly two more full-frame detections per shutter. `RotatedBoxMapping.unmap`
    /// is angle-agnostic and handles +/-90 directly.
    let rotationAngles: [Double]

    /// IoU threshold for the final merge across all passes. Matches the tiled detector's default.
    let mergeIoUThreshold: Double

    /// Temporal/burst union (spec 4.4) is OFF by default. The live preview and the full-res still
    /// are NOT proven to share an aspect/crop at runtime, so a naive scale could mis-place blur
    /// boxes. See `process(_:roster:recentLiveBoxes:)` for the full reasoning. Flip ON only once the
    /// live<->still mapping is verified on device.
    let temporalUnionEnabled: Bool

    /// Second-detector / dual-engine seam (spec 4.6). Each `FaceDetecting` runs on the upright
    /// full-res frame and its boxes are unioned into the candidate set before the final NMS, so a
    /// face must evade BOTH engines to slip through. Defaults to `[]` — byte-for-byte Vision-only
    /// behaviour — because the actual model is a PENDING HUMAN DECISION (YuNet is the lead candidate:
    /// small, Apache-2.0, CoreML-convertible). The seam is ready: a CoreML `FaceDetecting` can be
    /// dropped in here with no other change. Fail-soft: a secondary failure contributes nothing.
    let secondaryDetectors: [FaceDetecting]

    /// The shared recognition engine, composed from this processor's collaborators so the still path
    /// runs the identical detect -> crop -> embed -> match kernel the bench measures and the live
    /// viewfinder shares. The processor keeps only its app-only bits (head fallback, ReviewItem).
    private let engine: RecognitionEngine

    #if DEBUG
    /// DEBUG-ONLY per-face telemetry sink (A-B rig). `ReviewFace` deliberately carries only what the
    /// review UI needs, so the engine's per-face diagnostics — the UNCONDITIONAL best candidate
    /// (`bestPersonName` / `bestScore`), `eyesAligned`, `embedFailed` — are dropped at the map below and
    /// are unrecoverable downstream. This optional sink hands the raw `[RecognizedFace]` to an observer
    /// BEFORE that loss, so a device run can record why a face was rejected without re-running
    /// recognition. nil in production assembly; installed only by the Mode-B import path via
    /// `withABRecognitionDiagnostics` (see ABRecognitionDiagnostics.swift). Value payload only — no
    /// CGImage, no pixels, no embeddings — so it stays `@Sendable`-clean across the importer's detached
    /// compute task. Compiled out of Release entirely.
    var debugRecognitionObserver: (@Sendable (_ faces: [RecognizedFace], _ imageSize: CGSize,
                                              _ rosterCount: Int, _ headFallbackCount: Int) -> Void)?
    #endif

    init(detector: any TiledFaceDetecting = TiledFaceDetector(),
         pipeline: RecognitionPipeline,
         baseDetector: FaceDetector = FaceDetector(),
         bodyDetector: HumanBodyDetecting = HumanBodyDetector(),
         rotationAngles: [Double] = [30, -30, 90, -90],
         mergeIoUThreshold: Double = 0.4,
         temporalUnionEnabled: Bool = false,
         secondaryDetectors: [FaceDetecting] = []) {
        self.detector = detector
        self.baseDetector = baseDetector
        self.pipeline = pipeline
        self.bodyDetector = bodyDetector
        self.rotationAngles = rotationAngles
        self.mergeIoUThreshold = mergeIoUThreshold
        self.temporalUnionEnabled = temporalUnionEnabled
        self.secondaryDetectors = secondaryDetectors
        self.engine = RecognitionEngine(pipeline: pipeline,
                                        tiledDetector: detector,
                                        baseDetector: baseDetector,
                                        rotationAngles: rotationAngles,
                                        mergeIoUThreshold: mergeIoUThreshold,
                                        secondaryDetectors: secondaryDetectors)
    }

    func process(_ image: CGImage, roster: [EnrolledPerson]) -> ReviewItem? {
        process(image, roster: roster, recentLiveBoxes: [])
    }

    /// - Parameter recentLiveBoxes: face boxes carried forward from recent live-preview frames,
    ///   normalised to the live frame's [0,1] space (origin top-left). Unioned into the candidate
    ///   set ONLY when `temporalUnionEnabled` is true. The normalisation makes the scale to the
    ///   still resolution-independent, but it assumes the live preview and the still share aspect
    ///   ratio and orientation. They share orientation (identical `.oriented(...)` handling in
    ///   CameraSession) but their aspect/crop is NOT guaranteed equal across devices/formats, which
    ///   is why the union is gated off until verified on device. Over-detection here is otherwise
    ///   safe (fail-closed + reviewable); a mis-placed box is the one failure we will not risk.
    func process(_ image: CGImage,
                 roster: [EnrolledPerson],
                 recentLiveBoxes: [CGRect]) -> ReviewItem? {
        // The app passes an already-upright full-res frame, so orientation is `.up` (a no-op in the
        // engine — byte-identical to passing the CGImage straight through). All detection, the
        // rotation passes, the gated temporal union, the secondary-detector union, the NMS merge and
        // the per-face embed -> match now live ONCE in the engine; nothing about that decision is
        // duplicated here. Fail-closed: engine returns nil (detection failed) -> nothing to review.
        guard let recognized = engine.recognizeStill(in: image,
                                                      orientation: .up,
                                                      against: roster,
                                                      recentLiveBoxes: recentLiveBoxes,
                                                      temporalUnionEnabled: temporalUnionEnabled)
        else { return nil }

        // Whole-capture "recognition unavailable" detection (issue #59): when there WAS at least one
        // detected face but EVERY one failed to embed, the embedding pipeline is wholly down (e.g. the
        // CoreML model failed to load) — no face could be matched, so all fell to fail-closed/hidden.
        // That is correct behaviour but it inverts the promise (the user's own people come back blurred),
        // so we flag the ReviewItem and the review screen shows a banner. A capture where only SOME faces
        // failed to embed does NOT trip this — those stay individually fail-closed with no banner. An
        // empty `recognized` (no faces at all) is not an outage, so it stays false.
        let recognitionUnavailable = !recognized.isEmpty && recognized.allSatisfy(\.embedFailed)

        // Map each recognised/stranger face to a ReviewFace. A stranger (no match) starts hidden;
        // a recognised face starts shown and carries the matched person's name for the review caption.
        var reviewFaces: [ReviewFace] = recognized.map {
            // Thread the REAL server person id through: it's the key the publish/distribute path resolves each
            // recognised child's per-Click sharing consent under. nil for a stranger (no match) → the shared-copy
            // masker leaves that face obscured, fail-closed. The per-face review UUID (`ReviewFace.id`) stays a
            // separate identity used for review-UX selection only.
            ReviewFace(rect: $0.rect, isMatch: $0.isMatch, isHidden: !$0.isMatch, name: $0.personName ?? "",
                       personID: $0.personID,
                       // AI4 dev diagnostic: carry the cosine match score so the Light Table marker can show
                       // it after the name in a developer build. Privacy-inert telemetry; the caption reads it
                       // only under MYCLICK_DEVELOPER and it is never written into the saved photo.
                       similarity: $0.similarity,
                       // G10 — carry the engine's identification-floor refusal so the review menus withhold
                       // roster names and the teach seam refuses (`.tooSmallToLearn`). The face itself is
                       // already fail-closed hidden via isMatch=false; the flag never fires the issue-#59
                       // banner above, because the engine keeps `embedFailed` false for a sub-floor face.
                       belowSizeFloor: $0.belowSizeFloor)
        }

        // Person-segmentation head fallback (step D), app-only. One extra full-frame Vision human-body
        // pass; for each body whose head region has no confirmed face, blur the head ("we see a person,
        // we couldn't lock the face, so we hide where the face must be"). Blur-only: NO embed/match.
        // Fail-soft: detectBodies returns [] on failure, so this degrades to "faces only".
        // G10 ruling R5 — head fallbacks are NOT flagged `belowSizeFloor`: they were never scored for a
        // DIFFERENT reason (no confirmed face to score, not a face too small to score), and the flag's
        // one meaning is "the engine refused a detected face on size".
        let originalSize = CGSize(width: image.width, height: image.height)
        let bodyRects = bodyDetector.detectBodies(in: image)
        let faceRects = reviewFaces.map(\.rect)
        for head in HeadFallback.headFallbackBoxes(bodyRects: bodyRects, faceRects: faceRects) {
            // Clamp to the image like every other candidate pass, so an out-of-bounds body (e.g. a
            // future detector) can never push a head box past the image edge (FIX 8).
            let clamped = head.integral.intersection(CGRect(origin: .zero, size: originalSize))
            guard !clamped.isEmpty else { continue }
            reviewFaces.append(ReviewFace(rect: clamped, isMatch: false, isHidden: true))
        }

        #if DEBUG
        // Report what the pipeline ACTUALLY decided (never a second recognition run), after the head
        // fallback so the observer can report how many boxes were blur-only fallbacks rather than
        // matched/rejected faces. `recognized` is the detected-face set; the remainder of `reviewFaces`
        // is the fallback.
        debugRecognitionObserver?(recognized, originalSize, roster.count,
                                  reviewFaces.count - recognized.count)
        #endif

        return ReviewItem(id: UUID(), original: image, faces: reviewFaces,
                          recognitionUnavailable: recognitionUnavailable)
    }
}
