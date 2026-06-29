// MyClick/Camera/CaptureProcessor.swift
import Foundation
import CoreGraphics
import RecognitionKit
#if MYCLICK_DEVELOPER
import os   // DEV-ONLY: crop-fallback-rate probe logger (issue #274); not linked in a public build.
#endif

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

    #if MYCLICK_DEVELOPER
    /// DEV-ONLY structured logger for the recognition crop-fallback-rate probe (issue #274). One line
    /// per processed capture records how many detected faces took the eye-landmark ALIGNED crop vs the
    /// square-margin FALLBACK (the cratering path), so the TRUE on-device fallback rate can be read from
    /// device logs and compared to the macOS-Vision bench figure (~36% fallback on group/distant shots).
    /// COUNTS / RATES ONLY — no images, no embeddings, no names, no PII — and the whole channel is
    /// compiled out of release via `MYCLICK_DEVELOPER`. This is INSTRUMENTATION ONLY: it observes the
    /// `eyesAligned` flag the engine already produces and never touches the alignment/crop/fallback
    /// decision, which is the deferred #274 fix.
    private static let alignmentProbeLog = Logger(subsystem: "camera.myclick.ios", category: "recognition")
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

        #if MYCLICK_DEVELOPER
        // DEV-ONLY crop-fallback-rate probe (issue #274). The matcher crops each face either eye-landmark
        // ALIGNED (the canonical ArcFace framing the 0.40 threshold is calibrated for) or via the
        // square-margin FALLBACK when no eyes are found — and the fallback's match score craters. The
        // engine already carries the per-face choice on `eyesAligned`; we only OBSERVE and log the
        // aggregate here. `eyesAligned == nil` means no crop was produced at all (embed failed / no
        // alignment) — counted separately as `noCrop` so it never skews the aligned-vs-fallback rate.
        // COUNTS / RATES ONLY — no pixels, no embeddings, no names. INSTRUMENTATION ONLY: nothing here
        // changes the crop / alignment / fallback decision (that is the deferred #274 fix).
        let totalFaces = recognized.count
        let aligned = recognized.lazy.filter { $0.eyesAligned == true }.count
        let fellBack = recognized.lazy.filter { $0.eyesAligned == false }.count
        let noCrop = recognized.lazy.filter { $0.eyesAligned == nil }.count
        // Rate is over the faces that DID produce a crop (aligned + fellBack); a noCrop face never chose a
        // path. Guard the zero-denominator case so an all-noCrop or face-free capture logs 0, not NaN.
        let cropped = aligned + fellBack
        let fallbackRate = cropped > 0 ? Double(fellBack) / Double(cropped) : 0
        Self.alignmentProbeLog.info(
            "recog-crop-fallback faces=\(totalFaces, privacy: .public) aligned=\(aligned, privacy: .public) fellBack=\(fellBack, privacy: .public) noCrop=\(noCrop, privacy: .public) fallbackRate=\(fallbackRate, format: .fixed(precision: 2), privacy: .public)"
        )
        #endif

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
                       personID: $0.personID)
        }

        // Person-segmentation head fallback (step D), app-only. One extra full-frame Vision human-body
        // pass; for each body whose head region has no confirmed face, blur the head ("we see a person,
        // we couldn't lock the face, so we hide where the face must be"). Blur-only: NO embed/match.
        // Fail-soft: detectBodies returns [] on failure, so this degrades to "faces only".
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

        return ReviewItem(id: UUID(), original: image, faces: reviewFaces,
                          recognitionUnavailable: recognitionUnavailable)
    }
}
