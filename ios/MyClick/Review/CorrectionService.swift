// MyClick/Review/CorrectionService.swift
import Foundation
import CoreGraphics
import RecognitionKit

/// The teach seam PROTOCOL §4.7 drives — today primarily the Light Table "Who is this?" path: turn a tapped,
/// wrongly-obscured face into a quality-gated embedding folded into an existing member's profile. A protocol so
/// `ReviewQueue` (and tests) can fake the outcomes directly, without driving Vision/CoreML.
protocol FaceCorrecting {
    /// Teach `personID`'s profile from the wrongly-obscured `faceRect` on the in-memory `original`. Returns
    /// the outcome; never throws (gate / unknown-id / storage failures are reported, not swallowed). The
    /// un-blur is the caller's — and the caller must NOT un-blur on `.faceNotConfirmed` (proximity guard).
    func teach(personID: UUID, faceRect: CGRect, in original: CGImage) -> CorrectionService.TeachOutcome
}

/// The app-side half of deliberate-correction enrolment (PROTOCOL §4.7, slice d2). Turns a tapped,
/// wrongly-obscured face on the Light Table "Who is this?" path into a quality-gated embedding and folds it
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
///   - **Proximity guard (spec §14).** The re-detected box must SUBSTANTIALLY OVERLAP the face the user
///     tapped (`confirmsTappedFace`: IoU >= `proximityMinIoU`, or mutual centre containment for boxes of
///     very different tightness). If reverse-detection cannot confirm the indicated face — nothing
///     re-detects, or only a non-overlapping neighbour does — the correction is REFUSED with nothing
///     learned (`.faceNotConfirmed`): a tap can never silently teach the system a different face than the
///     one under the finger.
///   - **Occlusion inferred conservatively (spec §14).** If eye-landmark alignment was NOT possible on the
///     corrected crop (`FaceAlignment` fell back to the square-margin path), the capture is stored
///     `occludesEyes = true` — the sunglasses tier, which only ever TIGHTENS its matching bar. A
///     mis-inference can over-restrict a capture; it can never loosen one. `variant` stays nil: eyewear
///     variants are user-declared at enrolment, never inferred here.
///   - **Step 3 — embed on-device, then ZERO the crop.** MobileFaceNet extracts the embedding via
///     `pipeline.embed`; the aligned crop is a local that goes out of scope the instant the embedding is
///     out — no crop pixels are retained, none are written. (Swift releases the CGImage at scope end; we
///     hold no reference to it past the embed call, so it cannot leak into the roster or to disk.)
///
/// What the d1 core owns (unchanged here): the never-mint guarantee (`UnknownPersonError` for an unknown
/// id), the quality gate re-check (`CorrectionQualityError`), the `isCorrection = true` provenance stamp,
/// and the §4.4 budget (prune-best-per-cell + cell-protected cap). This service NEVER mints a person and
/// NEVER touches an unknown id — the picker only ever offers existing roster members — but it still
/// surfaces the core's loud errors rather than swallowing them.
///
/// Fail-closed + fail-loud: if the face cannot be re-detected or confirmed, the teach is refused and the
/// caller is told WHY — and a storage failure is reported as a STORAGE failure (`.storageFailed`), never
/// dressed up as a quality refusal (spec §14: honest failure). The un-blur in the photo is the caller's
/// decision for every confirmed-face outcome (identity is the user's assertion — §4.7: a human looked at a
/// specific face and chose to act); on `.faceNotConfirmed` nothing is un-blurred either.
struct CorrectionService: FaceCorrecting {
    /// The embed seam (ISP, Refs #263). The teach path only embeds — it never matches, and it
    /// re-detects through its own injected `faceDetector`, not through the pipeline — so it depends on
    /// the narrow `FaceEmbedding` slice, not the full `RecognitionPipeline`. Reused, not re-implemented:
    /// the SAME embedder the live viewfinder and the shutter still run, so a corrected template lives in
    /// the identical embedding space as every sweep template.
    let pipeline: any FaceEmbedding
    /// Image-derived capture-quality scorer (shared RecognitionKit type, so the app and the bench compute
    /// the identical composite). Scores the corrected crop's context exactly as enrolment scores a sweep frame.
    let scorer: CaptureQualityScorer
    /// Folds the corrected capture into the named member's set (the d1 core). Existing-person-only; never
    /// mints. Returns the new capture's id IF it survived the §4.4 budget (the key its face-crop sidecar is
    /// persisted under, ADR-0007), or nil when the budget evicted it immediately — nothing landed, so no
    /// sidecar may be written.
    let appendCorrection: (_ personID: UUID, _ capture: CorrectedCapture) throws -> UUID?
    /// Persists the taught capture's encrypted face-crop sidecar (ADR-0007 / PROTOCOL §4.8 as amended
    /// 2026-06-11): the SUBJECT-MASKED context crop around the confirmed face (everything outside the
    /// face's expanded box blurred before persistence), with the matcher rect locating the aligned crop
    /// within it — or the bare aligned matcher crop with a nil rect when no mask could be rendered (the
    /// §4.8 fallback). Keyed by the surviving capture's id. Called ON SUCCESSFUL TEACH ONLY — a
    /// refused/evicted/failed correction stores no image. nil disables sidecar persistence (tests).
    let persistSidecar: ((_ jpegData: Data, _ captureID: UUID, _ matcherRect: CGRect?) -> Void)?
    /// Fired after a capture is successfully folded into the roster (the `.taught` path only). The owner
    /// hooks the live roster refresh here (spec §14 / finding 9): the viewfinder + capture pipeline must see
    /// the new template immediately, or the corrected child is re-obscured on the very next shot.
    let onTaught: () -> Void

    /// JPEG quality for the persisted matcher-crop sidecar (ADR-0007). The crop is a 112x112 alignment
    /// square, so ~0.8 keeps it audit-readable at a few KB.
    static let sidecarJPEGQuality: Double = 0.8

    /// Everything the d1 core needs to fold ONE corrected capture into a member's set. A named seam type so
    /// the variant/occlusion fields can never silently fall off the wiring again (they did, as positional
    /// closure params — review finding 5).
    struct CorrectedCapture: Equatable {
        let embedding: Embedding
        let pose: String
        let score: Double
        let yaw: Double
        let pitch: Double
        /// Always nil at teach time: eyewear variants are user-declared at enrolment, never inferred from a
        /// correction. Carried explicitly (not defaulted away downstream) so the seam stays honest.
        let variant: String?
        /// Conservative inference (spec §14): true when eye-landmark alignment was NOT possible on the
        /// corrected crop, which only ever TIGHTENS the capture's matching bar.
        let occludesEyes: Bool
    }

    /// How far (each side) the tapped face rect is expanded into the context crop the re-detect runs on, as a
    /// fraction of the rect size. Enough margin that the detector locks landmarks/pose reliably on a face the
    /// shutter pass already found; mirrors the spirit of `ManualFaceCapture.defaultCropFraction` (a local crop
    /// around the tap) but anchored on the known face rect rather than a raw point.
    static let contextMargin: CGFloat = 0.6

    /// The minimum intersection-over-union between the re-detected box and the tapped face rect for the
    /// re-detection to CONFIRM the tapped face (proximity guard, spec §14). 0.3 tolerates the normal
    /// detector-to-detector box jitter (the tapped rect came from the tiled shutter pass, the re-detect from
    /// a fresh Vision run on a crop) while refusing a neighbour: two distinct faces practically never
    /// overlap at 0.3 IoU.
    static let proximityMinIoU: Double = 0.3

    init(pipeline: any FaceEmbedding,
         faceDetector: FaceDetecting = FaceDetector(),
         scorer: CaptureQualityScorer = CaptureQualityScorer(),
         appendCorrection: @escaping (_ personID: UUID, _ capture: CorrectedCapture) throws -> UUID?,
         persistSidecar: ((_ jpegData: Data, _ captureID: UUID, _ matcherRect: CGRect?) -> Void)? = nil,
         onTaught: @escaping () -> Void = {}) {
        self.pipeline = pipeline
        self.faceDetector = faceDetector
        self.scorer = scorer
        self.appendCorrection = appendCorrection
        self.persistSidecar = persistSidecar
        self.onTaught = onTaught
    }

    private let faceDetector: FaceDetecting
    /// The subject-only blur compositor (spec §10): the taught capture's sidecar is the masked context
    /// crop around the CONFIRMED face — the same mask enrolment applies to its snapshots and sidecars.
    private let subjectBlur = SubjectBlurCompositor()

    /// The outcome of a teach attempt. The un-blur is the caller's job and tracks the outcome: every
    /// confirmed-face case still un-blurs (identity is the user's assertion), but `.faceNotConfirmed` must
    /// NOT un-blur — we could not confirm which face is under the finger, so we neither teach nor reveal
    /// (fail-closed). Each refusal names its honest reason so the UI never shows a misleading note.
    enum TeachOutcome: Equatable {
        /// The crop cleared the gate and was folded into the member's set.
        case taught
        /// Reverse-detection could not CONFIRM the tapped face (proximity guard, spec §14): nothing
        /// re-detected in the context crop, or the only re-detected box does not substantially overlap the
        /// tapped rect (a neighbour). Nothing was taught and nothing must be un-blurred — a tap can never
        /// silently teach (or reveal) a different face than the one under the finger.
        case faceNotConfirmed
        /// The confirmed crop was too poor to learn from (alignment/embed failed, OR the d1 core's
        /// `CorrectionQualityError` fired). The face still un-blurs in this photo; it just didn't improve
        /// the profile.
        case tooPoorToLearn
        /// G10 — the tapped face sits UNDER the identification floor (`Matcher.identificationFloorPx`,
        /// measured on the persisted face rect — the same analysed-frame pixel space the capture gate
        /// measured): too far away to add to a profile. KEPT DISTINCT from `.tooPoorToLearn` on purpose —
        /// "too far away" and "too blurry" are different refusals with different copy, and the menus
        /// already withhold roster names for such a face, so this arm is the service-side defence in depth
        /// (ruling R4: withheld at the offer AND refused at the service). The face still un-blurs in this
        /// photo (identity is the user's assertion, and the proximity guard DID confirm the tapped face);
        /// nothing is learned.
        case tooSmallToLearn
        /// The d1 core's never-mint guard fired (`UnknownPersonError`) — the id wasn't in the roster. Should
        /// not happen (the picker only offers existing members), but surfaced rather than crashed (fail-loud).
        case unknownPerson
        /// The capture cleared every gate but the roster WRITE failed (storage/persistence — e.g. the
        /// unreadable-roster guard, a disk error). Honest failure (spec §14): a failed write is reported as
        /// a storage failure, never dressed up as a poor crop. The face still un-blurs in this photo.
        case storageFailed
    }

    /// Teach `personID`'s profile from the wrongly-obscured `faceRect` on the in-memory `original`. Runs the
    /// §4.7 step 2/3 work (in-memory crop -> proximity confirm -> quality score -> align -> embed -> zero
    /// crop) then hands the already-extracted embedding to the d1 core. Returns the `TeachOutcome`; NEVER
    /// throws to the caller (every refusal is reported, not swallowed). The un-blur is the caller's job —
    /// for every outcome except `.faceNotConfirmed`, which must leave the blur in place.
    func teach(personID: UUID, faceRect: CGRect, in original: CGImage) -> TeachOutcome {
        let imageSize = CGSize(width: original.width, height: original.height)

        // Re-detect the face inside a context crop around the known face rect (on the in-memory original).
        // The shutter pass already located this face, so the detector almost always re-locks it; we re-run to
        // recover landmarks + pose, which the original ReviewFace does not carry. Map the detected box back
        // into full-image coords so the aligned crop is taken from the original (full resolution).
        let context = Self.contextCrop(around: faceRect, imageSize: imageSize)
        guard let cropped = original.cropping(to: context),
              let box = bestBox(in: cropped, cropOrigin: context.origin, near: faceRect) else {
            // Nothing re-detected at all: the indicated face is unconfirmed, so nothing may be learned and
            // nothing may be un-blurred (proximity guard, spec §14 — fail-closed).
            return .faceNotConfirmed
        }

        // PROXIMITY GUARD (spec §14): the nearest re-detected box must substantially overlap the tapped
        // rect. Without this, a tapped face that fails re-detection while a NEIGHBOUR sits in the context
        // crop would silently teach the neighbour — the exact mis-teach the guard exists to refuse.
        guard Self.confirmsTappedFace(detected: box.rect, tapped: faceRect) else {
            return .faceNotConfirmed
        }

        // G10 — THE IDENTIFICATION FLOOR, after the proximity confirm (so the refusal is about the face
        // the user actually indicated) and before any align/embed (nothing sub-floor may ever reach the
        // embedder from this path either). Measured on the PERSISTED face rect the caller handed in — the
        // same analysed-frame pixel space `RecognitionEngine.recognise` gated at capture time — not on the
        // fresh re-detected box, so the teach refuses exactly the faces the capture refused to score. AT
        // the floor (width == 40) proceeds; the refusal is strictly `<`, matching the engine. Defence in
        // depth (ruling R4): the menus already withhold roster names for a flagged face, and this arm
        // refuses any caller that reaches the service anyway. Nothing is taught; the un-blur stays the
        // caller's call, exactly as for `.tooPoorToLearn`.
        guard faceRect.width >= Matcher.identificationFloorPx else {
            return .tooSmallToLearn
        }

        // Align + embed exactly as enrolment/recognition do (one canonical space), REPORTING which path
        // produced the crop: if the eye-landmark path was not possible (no/degenerate eye landmarks), the
        // capture is stored eyes-occluded — conservative occlusion inference (spec §14), which only ever
        // tightens its matching bar. The aligned crop is a LOCAL held in memory only — never written in
        // the clear — and since ADR-0007 it lives until the teach outcome is known: on a SUCCESSFUL teach
        // its JPEG is sealed into the capture's encrypted sidecar (the one persisted image, PROTOCOL
        // §4.8), then the plaintext buffer is zeroed and the crop released; on every refusal it is
        // released with nothing stored (§4.7 step 3's zeroing, deferred to the end of this method).
        guard let (aligned, eyesAligned) = FaceAlignment.alignedCropReportingEyeAlignment(original, box),
              let embedding = try? pipeline.embed(face: aligned) else {
            return .tooPoorToLearn
        }

        // The SAME composite the enrolment harvest computes, scored against the nearest enrolment pose, in
        // the rear-camera (non-mirrored) transformed space — Mode A stills are rear-camera.
        let (pose, score, yaw, pitch) = Self.scoredPose(box: box, in: original, scorer: scorer)

        // Hand the already-extracted embedding to the d1 core. It re-checks the gate, stamps the correction
        // provenance, and applies the §4.4 budget. Surface its loud errors as outcomes; never swallow them,
        // and never misreport one (a storage failure is NOT a quality refusal — spec §14).
        let capture = CorrectedCapture(embedding: embedding, pose: pose, score: score,
                                       yaw: yaw, pitch: pitch,
                                       variant: nil,                  // never inferred from a correction
                                       occludesEyes: !eyesAligned)    // conservative: tighten-only
        do {
            let survivingID = try appendCorrection(personID, capture)
            // Sidecar on SUCCESSFUL teach only (ADR-0007 / PROTOCOL §4.8 as amended 2026-06-11): the
            // capture landed, so its sidecar image is sealed under the surviving capture's id — the
            // SUBJECT-MASKED context crop around the CONFIRMED face from the in-memory original (box-
            // based: everything outside the face's expanded box blurred, feathered; no segmentation),
            // with the matcher rect locating the aligned crop within it. The unmasked context never
            // outlives `maskedContext` — masking happens before any encode, so an unmasked context can
            // never be persisted. If the mask cannot be rendered, fall back to the protocol's named
            // minimum: the bare tight aligned matcher crop (nil rect — the legacy full-bleed form). A
            // budget-evicted correction (nil id) stored nothing on the roster, so it stores no image
            // either. Each JPEG plaintext buffer is zeroed the moment the sealed write returns. A
            // sidecar write failure is logged loudly by the wiring; it never fails the teach.
            if let survivingID, let persistSidecar {
                if let masked = subjectBlur.maskedContext(frame: original, faceBox: box.rect),
                   var jpeg = try? ImageCodec.encodeJPEG(masked.image, quality: Self.sidecarJPEGQuality) {
                    persistSidecar(jpeg, survivingID, masked.matcherRect)
                    jpeg.resetBytes(in: 0..<jpeg.count)   // zero the local plaintext buffer
                } else if var jpeg = try? ImageCodec.encodeJPEG(aligned, quality: Self.sidecarJPEGQuality) {
                    persistSidecar(jpeg, survivingID, nil)
                    jpeg.resetBytes(in: 0..<jpeg.count)   // zero the local plaintext buffer
                }
            }
            onTaught()   // the roster changed: let the owner refresh the live snapshot (finding 9)
            return .taught
        } catch is RosterStore.CorrectionQualityError {
            // The crop cleared our local floor's intent but the core's gate refused it: genuinely too poor.
            return .tooPoorToLearn
        } catch is RosterStore.UnknownPersonError {
            return .unknownPerson
        } catch {
            // Any other failure is a WRITE failure (e.g. the unreadable-roster guard, a disk error). Report
            // it as exactly that — fail loud, house rule — so the user is never told the crop was "too
            // blurry" when the truth is the profile could not be saved.
            return .storageFailed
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

    /// Whether a re-detected box CONFIRMS the tapped face rect (proximity guard, spec §14). Two clauses,
    /// either suffices:
    ///
    ///   1. **IoU >= `proximityMinIoU`** — the standard same-detection test, robust to ordinary box jitter
    ///      between the shutter pass and the re-detect.
    ///   2. **Mutual centre containment** — each box's centre lies inside the other. IoU collapses when one
    ///      detector boxes the face much tighter than the other (a tight box fully inside a loose box can
    ///      sit under 0.3 IoU on area ratio alone), but two boxes of the SAME face still contain each
    ///      other's centres; a neighbouring face's box does not (requiring it MUTUALLY — not just the
    ///      detected centre inside the tapped rect — keeps a small neighbour box that merely sits inside a
    ///      large tapped rect from passing).
    ///
    /// A neighbour face passes neither clause, so it can never be taught from this tap.
    static func confirmsTappedFace(detected: CGRect, tapped: CGRect) -> Bool {
        if iou(detected, tapped) >= proximityMinIoU { return true }
        return tapped.contains(CGPoint(x: detected.midX, y: detected.midY))
            && detected.contains(CGPoint(x: tapped.midX, y: tapped.midY))
    }

    /// Intersection-over-union of two rects, 0 when either is empty or they don't overlap.
    static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isEmpty else { return 0 }
        let interArea = Double(inter.width * inter.height)
        let unionArea = Double(a.width * a.height) + Double(b.width * b.height) - interArea
        guard unionArea > 0 else { return 0 }
        return interArea / unionArea
    }

    /// The nearest enrolment pose to a detected (yaw, pitch), plus the composite capture score against that
    /// pose's target. Mirrors `EnrolmentModel.compositeScore` (the same `poseQuality * imageQuality` math, in
    /// the same transformed space) so a corrected crop is gated on the IDENTICAL scale as a sweep frame.
    /// Mode A stills come from the REAR camera (non-mirrored), so the rear-camera transform applies: yaw is
    /// negated AND pitch is negated (`EnrolmentModel.matches`: `y = cameraIsFront ? yaw : -yaw; p = -pitch`).
    /// A rear still of a physically LEFT-turned face therefore lands on the `.left` cell — the same cell an
    /// enrolment sweep banks for the same physical look. Smile is irrelevant for a correction (we never
    /// target the smile cell), so no smile factor. Returns the RAW yaw/pitch to store (the core stores raw
    /// angles, matching enrolment's `QualityCapture`).
    static func scoredPose(box: FaceBox, in image: CGImage,
                           scorer: CaptureQualityScorer) -> (pose: String, score: Double, yaw: Double, pitch: Double) {
        let rawYaw = box.yaw ?? 0
        let rawPitch = box.pitch ?? 0
        // Transformed space (enrolment convention, REAR/non-mirrored still): yaw negated, pitch negated.
        let transformedY = -rawYaw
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
    /// rect's centre. Nearest is only the PICK — the proximity guard in `teach` then requires the picked box
    /// to actually CONFIRM the tapped rect (`confirmsTappedFace`), so a neighbour that crept into the
    /// context box can be picked here but never taught. Returns nil on a detector throw or no detections
    /// (fail-closed -> the caller refuses with `.faceNotConfirmed`).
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
