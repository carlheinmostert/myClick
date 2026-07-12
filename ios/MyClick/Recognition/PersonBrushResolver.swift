import CoreGraphics
import Foundation

/// Resolves a `PersonBrushMask` against the photo's known faces into a KEEP-SHARP decision for the
/// depth-of-field "auto-first-then-brush" refinement (Obscure Styles design spec section 4.1), and is
/// the shared brush→people bridge the removal tool reuses. Pure logic — no CoreImage, no Vision — so
/// the whole decision (auto-seed, brush→keep mapping, the STRANGER GUARD, fail-closed defaults) is
/// unit-testable off-device; the camera-less simulator can't segment synthetic images, but it can prove
/// this geometry.
///
/// THE HARD PRIVACY GUARANTEE: a stranger (a face the pipeline classifies as NOT a recognised, consented
/// member) can NEVER be brushed fully sharp. This resolver only ever returns a recognised face in the
/// `keptFaceIDs` (fully-sharp) set. A brush stroke that lands on a stranger routes into a SEPARATE
/// `refinedToFaceOnlyIDs` set (ADR-0039 two-way Refine): that stranger's obscure extent narrows to FACE-ONLY —
/// their body returns sharp to the composition while their FACE stays obscured. It is an aesthetic extent
/// control, NOT a reveal: a stranger is STRUCTURALLY ineligible for `keptFaceIDs`, so no brush geometry can
/// make their face sharp. The guarantee composes with the DoF renderer's own stranger-head knockout
/// (`DepthOfFieldRenderer.completeKeptMask` + the force-obscure of a refined head), so even a refined
/// stranger's now-sharp body can never surface their face.
enum PersonBrushResolver {

    /// One face the brush can act on. `isRecognised` == "a recognised, consented member we may keep
    /// sharp" (i.e. `!isHidden && !isRemoved`); anything else is a stranger for guard purposes.
    struct Candidate: Equatable {
        let id: UUID
        let rect: CGRect          // full-res image PIXELS, top-left origin (the FaceRecord convention)
        let isRecognised: Bool
    }

    /// The outcome of resolving a brush against the candidates.
    struct Resolution: Equatable {
        /// Recognised faces the brush selected — these stay FULLY SHARP (face and body). Everything not in
        /// here (and not in `refinedToFaceOnlyIDs`) melts.
        let keptFaceIDs: Set<UUID>
        /// Strangers a stroke overlapped — narrowed to FACE-ONLY (ADR-0039): body returns sharp, FACE stays
        /// obscured. A stranger can ONLY ever land here, never in `keptFaceIDs` (the structural guard). No
        /// biometric is ever created for them. The UI surfaces an honest "their body's back — the face stays
        /// blurred" nudge from this set.
        let refinedToFaceOnlyIDs: Set<UUID>

        /// True iff the sharpen brush brought at least one stranger's body back (drives the honest nudge).
        var didRefineStranger: Bool { !refinedToFaceOnlyIDs.isEmpty }
        /// FAIL-CLOSED signal: the brush engaged but resolved to nobody kept FULLY SHARP. The DoF option needs
        /// a recognised sharp anchor, so it REFUSES (renders nothing) rather than shipping an all-melted or
        /// leaky frame. Refining ONLY a stranger (no recognised subject kept) still counts as keeping nobody —
        /// the render is additive on top of a recognised kept subject (ADR-0039 §7).
        var keepsNobody: Bool { keptFaceIDs.isEmpty }
    }

    /// Map a brush over the candidate faces. Recognised faces the brush touches are KEPT fully sharp; strangers
    /// the brush touches are narrowed to FACE-ONLY (body sharp, face obscured); untouched faces are simply not
    /// kept (they melt). The stranger guard is unconditional: a stranger id can only ever land in
    /// `refinedToFaceOnlyIDs`, never in `keptFaceIDs` — so no brush can make a stranger's face sharp.
    static func resolve(brush: PersonBrushMask, candidates: [Candidate], imageSize: CGSize) -> Resolution {
        var kept: Set<UUID> = []
        var refinedToFaceOnly: Set<UUID> = []
        for c in candidates where brush.intersects(pixelRect: c.rect, imageSize: imageSize) {
            if c.isRecognised {
                kept.insert(c.id)                  // recognised + brushed → keep fully sharp
            } else {
                refinedToFaceOnly.insert(c.id)     // stranger + brushed → body back, FACE stays obscured
            }
        }
        return Resolution(keptFaceIDs: kept, refinedToFaceOnlyIDs: refinedToFaceOnly)
    }

    /// SEED the auto-kept brush state: a circular dab centred on each recognised face, so the moment the
    /// user enters brush mode the recognised people are ALREADY brushed-in — the user is CORRECTING auto,
    /// not starting from scratch (design spec section 4.1: "preserve the auto-kept set as the starting
    /// brush state"). Strangers are never seeded. `dabRadiusFraction` scales the seed dab to the face so
    /// it comfortably covers the face box; the DoF renderer segments the whole body from there.
    static func seed(recognisedFaces faces: [Candidate], imageSize: CGSize,
                     dabRadiusFraction: CGFloat = 0.6) -> PersonBrushMask {
        guard imageSize.width > 0, imageSize.height > 0 else { return PersonBrushMask() }
        let longest = max(imageSize.width, imageSize.height)
        var strokes: [PersonBrushMask.Stroke] = []
        for f in faces where f.isRecognised {
            let center = CGPoint(x: f.rect.midX / imageSize.width, y: f.rect.midY / imageSize.height)
            // Radius = a fraction of the face's longest side, expressed as a fraction of the image's
            // longest side so it feeds the normalised mask directly. Floored so a tiny face still seeds
            // a usable dab.
            let facePx = max(f.rect.width, f.rect.height) * dabRadiusFraction
            let radius = max(facePx / longest, 0.01)
            strokes.append(PersonBrushMask.Stroke.dab(atNormalized: center, radius: radius))
        }
        return PersonBrushMask(strokes: strokes)
    }
}
