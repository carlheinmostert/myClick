// MyClick/Review/CorrectionService.swift
import Foundation
import CoreGraphics
import RecognitionKit

/// The teach seam the review tray drives: turn a tapped, wrongly-obscured face into a quality-gated
/// embedding folded into an existing member's profile (PROTOCOL §4.7). A protocol so `ReviewQueue` can be
/// unit-tested with a fake that returns outcomes directly, without driving Vision/CoreML.
protocol FaceCorrecting {
    /// Teach `personID`'s profile from the wrongly-obscured `faceRect` on the in-memory `original`. Returns
    /// the outcome; never throws (gate / unknown-id are reported, not swallowed). The un-blur is the caller's.
    func teach(personID: UUID, faceRect: CGRect, in original: CGImage) -> CorrectionService.TeachOutcome
}

/// The app-side half of deliberate-correction enrolment (PROTOCOL §4.7, slice d2). Turns a tapped,
/// wrongly-obscured face on the post-shutter review screen into a quality-gated embedding and folds it
/// into an EXISTING roster member's set via `RosterStore.appendCorrection` (the d1 core).
///
/// What this layer owns (the §4.7 steps the core deliberately does NOT do, because the core never holds
/// an image):
///
///   - **Step 2 — in-memory crop + quality gate.** It re-detects the face inside a context crop around the
///     tapped face rect on the IN-MEMORY original (Flow A — never written to disk), aligns it with the same
///     `FaceAlignment.alignedCrop` enrolment and recognition use, and computes the SAME composite capture
///     score (`CaptureQualityScorer`: `poseQuality * imageQuality`) the enrolment harvest computes, scored
///     against the nearest enrolment pose. The d1 core then re-checks `score >= correctionQualityGate` and
///     refuses a poor crop loudly.
///   - **Step 3 — embed on-device, then ZERO the crop.** MobileFaceNet extracts the embedding via
///     `pipeline.embed`; the aligned crop is a local that goes out of scope the instant the embedding is
///     out — no crop pixels are retained, none are written. (Swift releases the CGImage at scope end; we
///     hold no reference to it past the embed call, so it cannot leak into the roster or to disk.)
///
/// What the d1 core owns (unchanged here): the never-mint guarantee (`UnknownPersonError` for an unknown
/// id), the quality gate re-check (`CorrectionQualityError`), the `isCorrection = true` provenance stamp,
/// and the §4.4 budget (prune-best-per-cell + hard cap). This service NEVER mints a person and NEVER
/// touches an unknown id — the picker only ever offers existing roster members — but it still surfaces the
/// core's loud errors rather than swallowing them.
///
/// Fail-closed + fail-loud: if the face cannot be re-detected, aligned, or embedded, the teach is refused
/// and the caller is told WHY (a quiet, honest note). The un-blur in the photo is the caller's decision and
/// happens regardless — identity is the user's assertion (§4.7: a human looked at a specific face and chose
/// to act); teaching the profile is the best-effort, quality-gated extra.
struct CorrectionService: FaceCorrecting {
    /// The shared recognition pipeline (detect + embed). Reused, not re-implemented — the SAME embedder the
    /// live viewfinder and the shutter still run, so a corrected template lives in the identical embedding
    /// space as every sweep template.
    let pipeline: RecognitionPipeline
    /// Image-derived capture-quality scorer (shared RecognitionKit type, so the app and the bench compute
    /// the identical composite). Scores the corrected crop's context exactly as enrolment scores a sweep frame.
    let scorer: CaptureQualityScorer
    /// Folds the corrected capture into the named member's set (the d1 core). Existing-person-only; never mints.
    let appendCorrection: (_ personID: UUID, _ embedding: Embedding, _ pose: String,
                           _ score: Double, _ yaw: Double, _ pitch: Double) throws -> Void

    /// How far (each side) the tapped face rect is expanded into the context crop the re-detect runs on, as a
    /// fraction of the rect size. Enough margin that the detector locks landmarks/pose reliably on a face the
    /// shutter pass already found; mirrors the spirit of `ManualFaceCapture.defaultCropFraction` (a local crop
    /// around the tap) but anchored on the known face rect rather than a raw point.
    static let contextMargin: CGFloat = 0.6

    init(pipeline: RecognitionPipeline,
         faceDetector: FaceDetecting = FaceDetector(),
         scorer: CaptureQualityScorer = CaptureQualityScorer(),
         appendCorrection: @escaping (_ personID: UUID, _ embedding: Embedding, _ pose: String,
                                      _ score: Double, _ yaw: Double, _ pitch: Double) throws -> Void) {
        self.pipeline = pipeline
        self.faceDetector = faceDetector
        self.scorer = scorer
        self.appendCorrection = appendCorrection
    }

    private let faceDetector: FaceDetecting

    /// The outcome of a teach attempt. The un-blur is NOT represented here — it always happens (the caller
    /// flips the face) — this only reports whether the profile was taught and, if not, why (so the UI can show
    /// the quiet, honest note rather than silently swallowing a refusal).
    enum TeachOutcome: Equatable {
        /// The crop cleared the gate and was folded into the member's set.
        case taught
        /// The crop was too poor to learn from (re-detect / alignment / embed failed, OR the d1 core's
        /// `CorrectionQualityError` fired). The face still un-blurs in this photo; it just didn't improve the
        /// profile. Carries the member's name for the note copy ("too blurry to add to <name>'s profile").
        case tooPoorToLearn
        /// The d1 core's never-mint guard fired (`UnknownPersonError`) — the id wasn't in the roster. Should
        /// not happen (the picker only offers existing members), but surfaced rather than crashed (fail-loud).
        case unknownPerson
    }

    /// Teach `personID`'s profile from the wrongly-obscured `faceRect` on the in-memory `original`. Runs the
    /// §4.7 step 2/3 work (in-memory crop -> quality score -> align -> embed -> zero crop) then hands the
    /// already-extracted embedding to the d1 core. Returns the `TeachOutcome`; NEVER throws to the caller for
    /// the gate / unknown-id cases (they are reported, not swallowed). The un-blur is the caller's job.
    func teach(personID: UUID, faceRect: CGRect, in original: CGImage) -> TeachOutcome {
        let imageSize = CGSize(width: original.width, height: original.height)

        // Re-detect the face inside a context crop around the known face rect (on the in-memory original).
        // The shutter pass already located this face, so the detector almost always re-locks it; we re-run to
        // recover landmarks + pose, which the original ReviewFace does not carry. Map the detected box back
        // into full-image coords so the aligned crop is taken from the original (full resolution).
        let context = Self.contextCrop(around: faceRect, imageSize: imageSize)
        guard let cropped = original.cropping(to: context),
              let box = bestBox(in: cropped, cropOrigin: context.origin, near: faceRect) else {
            return .tooPoorToLearn
        }

        // Align + embed exactly as enrolment/recognition do (one canonical space). The aligned crop is a
        // LOCAL — it is never stored, never written, and goes out of scope the moment `embed` returns, so the
        // crop pixels are released right after the embedding is out (Flow A, §4.7 step 3: "the crop is then
        // zeroed"). We hold no reference to it past this point.
        guard let aligned = FaceAlignment.alignedCrop(original, box),
              let embedding = try? pipeline.embed(face: aligned) else {
            return .tooPoorToLearn
        }
        // `aligned` is now dead; the embedding is the only artefact we carry forward.

        // The SAME composite the enrolment harvest computes, scored against the nearest enrolment pose. The
        // still is not mirrored (cameraIsFront = false), so yaw is not negated — only pitch, as in enrolment.
        let (pose, score, yaw, pitch) = Self.scoredPose(box: box, in: original, scorer: scorer)

        // Hand the already-extracted embedding to the d1 core. It re-checks the gate, stamps the correction
        // provenance, and applies the §4.4 budget. Surface its loud errors as outcomes; never swallow them.
        do {
            try appendCorrection(personID, embedding, pose, score, yaw, pitch)
            return .taught
        } catch let e as RosterStore.CorrectionQualityError {
            _ = e   // the crop cleared our local floor's intent but the core's gate refused it: too poor.
            return .tooPoorToLearn
        } catch is RosterStore.UnknownPersonError {
            return .unknownPerson
        } catch {
            // Any other write failure (e.g. an unreadable-roster guard). Not a learn — report it as such so the
            // user is never told the profile improved when it did not. The un-blur in the photo still stands.
            return .tooPoorToLearn
        }
    }

    // MARK: - Geometry + scoring (pure, unit-tested)

    /// A context box around the known face rect, expanded by `contextMargin` on each side and clamped fully
    /// inside the image. Integral so `cropping(to:)` lands on whole pixels.
    static func contextCrop(around faceRect: CGRect, imageSize: CGSize) -> CGRect {
        let mx = faceRect.width * contextMargin
        let my = faceRect.height * contextMargin
        let expanded = faceRect.insetBy(dx: -mx, dy: -my)
        let bounds = CGRect(origin: .zero, size: imageSize)
        return expanded.intersection(bounds).integral
    }

    /// The nearest enrolment pose to a detected (yaw, pitch), plus the composite capture score against that
    /// pose's target. Mirrors `EnrolmentModel.compositeScore` (the same `poseQuality * imageQuality` math, in
    /// the same transformed space) so a corrected crop is gated on the IDENTICAL scale as a sweep frame. The
    /// still is not mirrored, so `cameraIsFront = false`: pitch is negated, yaw is not. Smile is irrelevant for
    /// a correction (we never target the smile cell), so no smile factor. Returns the RAW yaw/pitch to store
    /// (the core stores raw angles, matching enrolment's `QualityCapture`).
    static func scoredPose(box: FaceBox, in image: CGImage,
                           scorer: CaptureQualityScorer) -> (pose: String, score: Double, yaw: Double, pitch: Double) {
        let rawYaw = box.yaw ?? 0
        let rawPitch = box.pitch ?? 0
        // Transformed space (enrolment convention, rear/non-mirrored still): yaw unchanged, pitch negated.
        let transformedY = rawYaw
        let transformedP = -rawPitch

        // Nearest enrolment pose by Euclidean distance from its (transformed) target. `.smile` shares
        // `.straight`'s frontal target but needs a real smile we don't measure here, so exclude it — a frontal
        // correction lands on `.straight`, the canonical frontal cell.
        let candidates = EnrolmentPose.allCases.filter { $0 != .smile }
        let nearest = candidates.min { a, b in
            let ta = EnrolmentModel.target(for: a), tb = EnrolmentModel.target(for: b)
            let da = distance(transformedY - ta.y, transformedP - ta.p)
            let db = distance(transformedY - tb.y, transformedP - tb.p)
            return da < db
        } ?? .straight

        let goal = EnrolmentModel.target(for: nearest)
        let poseQ = scorer.poseQuality(yaw: transformedY, pitch: transformedP,
                                       targetYaw: goal.y, targetPitch: goal.p)
        let faceFraction = Double(box.rect.width) / Double(max(image.width, 1))
        let imageQ = scorer.imageQuality(sharpness: scorer.sharpness(image),
                                         luminance: scorer.meanLuminance(image),
                                         faceFraction: faceFraction)
        let score = poseQ * imageQ
        return (nearest.name, score, rawYaw, rawPitch)
    }

    // MARK: - Re-detection

    /// Detect inside the context crop and return the box (in FULL-IMAGE coords) NEAREST the original face
    /// rect's centre, so we lock the face the user tapped rather than a neighbour that crept into the context
    /// box. Returns nil on a detector throw or no detections (fail-closed -> the caller reports "too poor").
    private func bestBox(in cropped: CGImage, cropOrigin: CGPoint, near faceRect: CGRect) -> FaceBox? {
        let boxes: [FaceBox]
        do { boxes = try faceDetector.detectFaces(in: cropped) } catch { return nil }
        guard !boxes.isEmpty else { return nil }
        let targetCentre = CGPoint(x: faceRect.midX, y: faceRect.midY)
        // Map each detected box (crop-local) back to full-image coords, keeping its landmarks/pose, then pick
        // the one whose centre is closest to the tapped face's centre.
        let mapped: [FaceBox] = boxes.map { b in
            FaceBox(rect: b.rect.offsetBy(dx: cropOrigin.x, dy: cropOrigin.y),
                    yaw: b.yaw, pitch: b.pitch, roll: b.roll,
                    leftEye: b.leftEye.map { CGPoint(x: $0.x + cropOrigin.x, y: $0.y + cropOrigin.y) },
                    rightEye: b.rightEye.map { CGPoint(x: $0.x + cropOrigin.x, y: $0.y + cropOrigin.y) },
                    smile: b.smile)
        }
        return mapped.min { a, b in
            let da = distance(Double(a.rect.midX - targetCentre.x), Double(a.rect.midY - targetCentre.y))
            let db = distance(Double(b.rect.midX - targetCentre.x), Double(b.rect.midY - targetCentre.y))
            return da < db
        }
    }
}

/// Euclidean magnitude. A small free helper so the comparators above don't collide with the overloaded
/// `hypot` from Darwin (CGFloat vs Double) — kept private to this file.
private func distance(_ a: Double, _ b: Double) -> Double { (a * a + b * b).squareRoot() }
