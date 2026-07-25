import CoreGraphics
import Foundation

/// Resolves a "brush to remove" stroke into a removal DECISION (Obscure Styles design spec section 4.2,
/// person-removal v2 — the brush-to-trace targeting that REPLACES the failed whole-scene silhouette outline).
/// The user drags over the person to erase; this pure decision maps that stroke onto the photo's known faces:
///
///   1. A stroke over a RECOGNISED, consented person targets them for a NAMED confirm
///      ("Remove Lauren from this photo?") — founder-approved 2026-07-09 (build 1568 F3). Removing your own
///      person from your own photo leaks nothing and creates no biometric; the named confirm is the UX rail,
///      not a hard refuse. The entanglement gate (pixel damage to a KEPT neighbour) still refuses at erase time.
///   2. A stroke over a detected STRANGER targets that stranger's face box — the reliable single-instance erase
///      path (`PersonRemover.remove(targetFaceRect:)`), which segments the whole body from the face and erases it.
///   3. A stroke over NO known face means an UNDETECTED person (the v1 "missed real people" failure): the caller
///      falls back to tracing the brushed region-of-interest with `PersonInstanceMasker.roiScopedMask`.
///
/// PURE — no CoreImage, no Vision — so the target choice is unit-testable off-device (the camera-less simulator
/// can't segment synthetic images, but it can prove this geometry). It reuses
/// `PersonBrushMask.intersects(pixelRect:imageSize:)` — the SAME hit-test the DoF refine brush uses — so
/// removal and depth-of-field share one "brush to indicate people" gesture family.
enum RemovalBrushResolver {

    /// One face the removal brush can act on. `isRecognised` == "a recognised, consented member"
    /// (i.e. `!isHidden && !isRemoved`); a stranger is a hidden, not-yet-removed face.
    struct Candidate: Equatable {
        let id: UUID
        let rect: CGRect          // full-res image PIXELS, top-left origin (the FaceRecord convention)
        let isRecognised: Bool
    }

    /// The outcome of resolving a removal brush against the candidate faces.
    enum Resolution: Equatable {
        /// The stroke landed on a detected face (recognised OR stranger) — erase that instance via the face-box
        /// path after the centre-screen confirm. The UI names a recognised person in the confirm copy.
        case targetFace(UUID)
        /// The stroke landed on no known face — an undetected person; trace the brushed ROI (roiScopedMask).
        case traceRegion
        /// Nothing actionable under the stroke (an empty brush) — a no-op; the caller clears the brush.
        case empty
    }

    /// Map a removal brush over the candidate faces. A recognised hit WINS over a stranger hit (named-confirm
    /// path — never silently erase your own person while aiming at a stranger). Otherwise the topmost
    /// (last-added) stranger the stroke touches is the target; with no face touched at all the caller traces the
    /// brushed region for an undetected person.
    static func resolve(brush: PersonBrushMask, candidates: [Candidate], imageSize: CGSize) -> Resolution {
        guard !brush.isEmpty else { return .empty }
        let touched = candidates.filter { brush.intersects(pixelRect: $0.rect, imageSize: imageSize) }
        // Recognised first — the named-confirm path (build 1568 F3). Topmost recognised wins on overlap.
        if let recognised = touched.reversed().first(where: { $0.isRecognised }) {
            return .targetFace(recognised.id)
        }
        // Topmost stranger next — a newer mask over an older one wins the overlap (mirrors the loupe tap router).
        if let stranger = touched.reversed().first(where: { !$0.isRecognised }) {
            return .targetFace(stranger.id)
        }
        return .traceRegion
    }
}
