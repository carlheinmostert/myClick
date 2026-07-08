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
/// member) can NEVER be brushed sharp. This resolver only ever returns a recognised face in the kept set;
/// a brush stroke that lands on a stranger is reported in `rejectedStrangerIDs` for gentle feedback and
/// is otherwise ignored — the stranger stays obscured/melted. The guarantee is STRUCTURAL (strangers are
/// never candidates for keeping), not dependent on the brush geometry being exact, and it composes with
/// the DoF renderer's own stranger-head knockout (`DepthOfFieldRenderer.completeKeptMask`), so even a
/// kept person's whole-body sharp mask can never surface a stranger's face.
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
        /// Recognised faces the brush selected — these stay SHARP. Everything not in here melts.
        let keptFaceIDs: Set<UUID>
        /// Strangers a stroke overlapped — REFUSED (never kept), surfaced only so the UI can give the
        /// gentle "this person isn't in your Click" nudge. No biometric is ever created for them.
        let rejectedStrangerIDs: Set<UUID>

        var didRejectStranger: Bool { !rejectedStrangerIDs.isEmpty }
        /// FAIL-CLOSED signal: the brush engaged but resolved to nobody kept. The DoF option then has no
        /// sharp subject and REFUSES (renders nothing) rather than shipping an all-melted or leaky frame.
        var keepsNobody: Bool { keptFaceIDs.isEmpty }
    }

    /// Map a brush over the candidate faces. Recognised faces the brush touches are KEPT; strangers the
    /// brush touches are REJECTED (never kept); untouched faces are simply not kept (they melt). The
    /// stranger guard is unconditional: a stranger id can only ever land in `rejectedStrangerIDs`.
    static func resolve(brush: PersonBrushMask, candidates: [Candidate], imageSize: CGSize) -> Resolution {
        var kept: Set<UUID> = []
        var rejected: Set<UUID> = []
        for c in candidates where brush.intersects(pixelRect: c.rect, imageSize: imageSize) {
            if c.isRecognised {
                kept.insert(c.id)          // recognised + brushed → keep sharp
            } else {
                rejected.insert(c.id)      // stranger + brushed → REFUSED, stays obscured (privacy guard)
            }
        }
        return Resolution(keptFaceIDs: kept, rejectedStrangerIDs: rejected)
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
