import Foundation
import CoreGraphics

/// Where a face region came from. `.detected` is the pipeline's own call (precise outline,
/// non-draggable in review); `.manual` is a human reverse-detection added in review (the backstop
/// for a face the machine missed). Manual regions are blur-only — never embedded, never matched —
/// and stay moveable + resizable until save.
enum FaceSource { case detected, manual }

/// The shape the on-demand obscurer should render for this region. The review obscurer feathers
/// every rect into an ellipse/silhouette regardless, so this is informational today; it records the
/// intended shape for a manual ellipse and keeps the door open for per-shape rendering later.
enum FaceShape { case rect, ellipse }

/// One detected face in a captured photo: the machine's identity call plus the effective
/// hide/show state (which the user can flip in review). `isHidden` starts as `!isMatch`.
struct ReviewFace: Identifiable {
    let id = UUID()
    var rect: CGRect      // full-res image pixel coords, top-left origin (mutable: manual faces move/resize)
    let isMatch: Bool     // machine: this face matched an enrolled person
    var isHidden: Bool    // effective: obscure this face when rendering / saving?
    var source: FaceSource = .detected   // .manual once a human reverse-detects a missed face
    var shape: FaceShape = .rect          // .ellipse for a manual final-fallback drop
    /// The matched person's name for a RECOGNISED face — the only faces the review screen captions
    /// (issue #3). Empty for strangers / fail-closed obscures / manual blurs / head fallbacks, which
    /// are never captioned: a caption is a positive signal of a known person, never a label hung on a
    /// face we don't have consent to remember. Carried from the capture-time match so the review caption
    /// matches the live viewfinder caption.
    var name: String = ""

    /// A human-added, blur-only face: hidden, never a match, manual origin.
    static func manual(rect: CGRect, shape: FaceShape) -> ReviewFace {
        ReviewFace(rect: rect, isMatch: false, isHidden: true, source: .manual, shape: shape)
    }
}

/// A pending photo awaiting human review. Holds the in-memory original (never written to disk)
/// plus per-face decisions; the obscured image is rendered on demand from these.
struct ReviewItem: Identifiable {
    let id: UUID
    let original: CGImage
    var faces: [ReviewFace]

    /// Faces currently obscured.
    var hiddenCount: Int { faces.filter { $0.isHidden }.count }
    /// Enrolled people kept sharp ("M members kept" in the trust chip).
    var keptYoursCount: Int { faces.filter { $0.isMatch && !$0.isHidden }.count }
    /// Rects to blur when rendering the obscured image.
    var blurRects: [CGRect] { faces.filter { $0.isHidden }.map { $0.rect } }
}

/// Render the obscured image for display and for saving. Fail-closed is the obscurer's contract
/// (it blurs exactly the rects passed); an empty set returns the original unchanged.
func obscuredImage(for item: ReviewItem, using obscurer: ImageObscuring) -> CGImage? {
    obscurer.obscure(item.original, blurring: item.blurRects)
}
