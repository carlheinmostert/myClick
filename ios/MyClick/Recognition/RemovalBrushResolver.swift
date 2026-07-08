import CoreGraphics
import Foundation

/// Resolves a "brush to remove" stroke into a removal DECISION (Obscure Styles design spec section 4.2,
/// person-removal v2 — the brush-to-trace targeting that REPLACES the failed whole-scene silhouette outline).
/// The user drags over the person to erase; this pure decision maps that stroke onto the photo's known faces:
///
///   1. RECOGNISED-OVERLAP REFUSAL. A stroke that touches a RECOGNISED, consented person REFUSES the whole
///      removal — you never erase your own people, only strangers (spec section 4.2, the hard invariant). The
///      recognised ids are surfaced so the UI can nudge gently ("only strangers can be removed").
///   2. A stroke over a detected STRANGER targets that stranger's face box — the reliable single-instance erase
///      path (`PersonRemover.remove(targetFaceRect:)`), which segments the whole body from the face and erases it.
///   3. A stroke over NO known face means an UNDETECTED person (the v1 "missed real people" failure): the caller
///      falls back to tracing the brushed region-of-interest with `PersonInstanceMasker.roiScopedMask`.
///
/// PURE — no CoreImage, no Vision — so the recognised-refusal guard and the target choice are unit-testable
/// off-device (the camera-less simulator can't segment synthetic images, but it can prove this geometry). It
/// reuses `PersonBrushMask.intersects(pixelRect:imageSize:)` — the SAME hit-test the DoF refine brush uses — so
/// removal and depth-of-field share one "brush to indicate people" gesture family.
enum RemovalBrushResolver {

    /// One face the removal brush can act on. `isRecognised` == "a recognised, consented member we must never
    /// erase" (i.e. `!isHidden && !isRemoved`); a stranger is a hidden, not-yet-removed face.
    struct Candidate: Equatable {
        let id: UUID
        let rect: CGRect          // full-res image PIXELS, top-left origin (the FaceRecord convention)
        let isRecognised: Bool
    }

    /// The outcome of resolving a removal brush against the candidate faces.
    enum Resolution: Equatable {
        /// The stroke crossed one or more RECOGNISED people — the whole removal is refused (spec section 4.2).
        case refusedRecognised(Set<UUID>)
        /// The stroke landed on a detected STRANGER — erase that stranger's instance via the face-box path.
        case targetStranger(UUID)
        /// The stroke landed on no known face — an undetected person; trace the brushed ROI (roiScopedMask).
        case traceRegion
        /// Nothing actionable under the stroke (an empty brush) — a no-op; the caller clears the brush.
        case empty
    }

    /// Map a removal brush over the candidate faces. Recognised-overlap always WINS (fail-closed refusal): if the
    /// stroke touches ANY recognised person the removal is refused, even if it also touches a stranger — a brush
    /// that grazes your child while aiming at a stranger must never risk erasing the child. Otherwise the topmost
    /// (last-added) stranger the stroke touches is the target; with no face touched at all the caller traces the
    /// brushed region for an undetected person.
    static func resolve(brush: PersonBrushMask, candidates: [Candidate], imageSize: CGSize) -> Resolution {
        guard !brush.isEmpty else { return .empty }
        let touched = candidates.filter { brush.intersects(pixelRect: $0.rect, imageSize: imageSize) }
        let recognisedHits = Set(touched.filter { $0.isRecognised }.map(\.id))
        if !recognisedHits.isEmpty { return .refusedRecognised(recognisedHits) }
        // Topmost stranger first — a newer mask over an older one wins the overlap (mirrors the loupe tap router).
        if let stranger = touched.reversed().first(where: { !$0.isRecognised }) {
            return .targetStranger(stranger.id)
        }
        return .traceRegion
    }
}
