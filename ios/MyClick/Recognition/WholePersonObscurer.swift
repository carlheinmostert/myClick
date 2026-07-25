import CoreImage
import CoreGraphics
import Foundation

/// WHOLE-PERSON MELT for the context-aware obscure-region policy (CLAUDE.md "obscuring is context-aware";
/// PROTOCOL.md §7.13; see `ObscureRegionPolicy`). When a render is SOFTENED (depth-of-field active) or a
/// person is a fully-melted stranger, the obscured region is the WHOLE traced BODY, not just the head — in a
/// soft scene a whole-person melt reads natural where in a sharp photo it would read aggressive.
///
/// It composes ON TOP of the existing FACE-FOCUSED obscure, so coverage is NEVER less than today:
///   1. The face is first obscured by the shared `ImageObscuring` (style + segmentation head cutout — the
///      exact review-path coverage). A nil here aborts fail-closed (the caller must not show a clear copy).
///   2. Each person's whole-body silhouette is then MELTED into a scene-blur bokeh, so no sharp body
///      survives. The body silhouette is traced with `PersonInstanceMasker` (the same instance segmentation
///      the DoF renderer uses).
///
/// FAIL-CLOSED body trace: the melt mask ALWAYS includes a conservative expanded torso region per face
/// (`failClosedRegion`), UNIONed with the traced silhouette when Vision succeeds. So a segmentation miss can
/// only ever GROW coverage — the person is still melted whole-body (head + torso) when the trace returns
/// nothing — and a hard CoreImage failure of the melt returns the already-face-obscured image (today's
/// coverage, face destroyed, never a leak), never nil-from-melt.
struct WholePersonObscurer {
    let masker: any PersonInstanceMasking
    let faceObscurer: any ImageObscuring

    init(masker: any PersonInstanceMasking = PersonInstanceMasker(),
         faceObscurer: any ImageObscuring = SegmentationObscurer()) {
        self.masker = masker
        self.faceObscurer = faceObscurer
    }

    // MARK: fail-closed geometry (pure — the "coverage never shrinks" guarantee lives here)

    /// Sideways growth on EACH side, as a fraction of face width — shoulders.
    static let shoulderWidthFraction: CGFloat = 0.75
    /// Upward growth, as a fraction of face height — hair / crown.
    static let crownFraction: CGFloat = 0.5
    /// Downward growth, as a fraction of face height — head + torso. A standing person is ~7-8 head-heights;
    /// ~4.5 face-heights below the face conservatively covers head + torso + upper legs.
    static let torsoFraction: CGFloat = 4.5

    /// The conservative whole-person box for a face when body segmentation cannot trace it (fail-closed).
    /// STRICTLY CONTAINS the face rect — grown up (crown), sideways (shoulders), and well DOWN into the torso —
    /// so the melt coverage is never less than the face-focused obscure ("coverage never shrinks"). Pure +
    /// static so the coverage guarantee is unit-tested without CoreImage.
    static func failClosedRegion(forFaceRect r: CGRect) -> CGRect {
        let dw = r.width * shoulderWidthFraction
        let up = r.height * crownFraction
        let down = r.height * torsoFraction
        return CGRect(x: r.minX - dw, y: r.minY - up,
                      width: r.width + 2 * dw, height: r.height + up + down)
    }

    /// The scene-blur (bokeh) radius for the melt — the SAME lens radius the DoF renderer uses, so a
    /// consent-melted person dissolves into the identical bokeh as the DoF strangers around them.
    static func meltRadius(forImage image: CGImage) -> Double {
        DepthOfFieldRenderer.sceneBlurRadius(forLongestSide: max(image.width, image.height))
    }

    // MARK: render

    /// Obscure each person (identified by `faceRects`) WHOLE-BODY on `image`: face-focused obscure first
    /// (today's coverage, style-correct), then a whole-body melt into scene-blur bokeh. Returns nil ONLY when
    /// the underlying face obscure itself fails (fail-closed bail — the caller must not show a clear copy); a
    /// whole-body melt failure degrades to the face-obscured image (never less coverage than today).
    func obscure(_ image: CGImage, faceRects: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
        guard !faceRects.isEmpty else { return image }
        guard let faceObscured = faceObscurer.obscure(image, blurring: faceRects, style: style,
                                                      quality: quality) else {
            return nil
        }
        return meltWholeBodies(over: faceObscured, faceRects: faceRects) ?? faceObscured
    }

    /// Melt each person's whole-body silhouette into scene-blur bokeh over `base` (already face-obscured). The
    /// melt mask is the UNION of the traced body silhouette (`PersonInstanceMasker`) and the fail-closed
    /// expanded torso regions, so coverage is never less than the expanded regions even when the trace returns
    /// nil. nil on a hard CoreImage failure (the caller keeps the face-obscured base — face destroyed, no leak).
    private func meltWholeBodies(over base: CGImage, faceRects: [CGRect]) -> CGImage? {
        let extent = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        let ciBase = CIImage(cgImage: base)
        let radius = Self.meltRadius(forImage: base)
        let h = CGFloat(base.height)

        // Whole-body coverage mask: expanded torso regions ALWAYS (fail-closed), traced silhouette unioned in
        // when Vision succeeds. White = melt. Top-left rects flipped into CoreImage's bottom-left space.
        guard var mask = MaskCanvas.black(extent: extent) else { return nil }
        let white = CIImage(color: .white)
        for r in faceRects {
            let region = Self.failClosedRegion(forFaceRect: r)
            let ciRect = CGRect(x: region.minX, y: h - region.maxY, width: region.width, height: region.height)
                .intersection(extent)
            guard !ciRect.isNull, ciRect.width > 0, ciRect.height > 0 else { continue }
            mask = white.cropped(to: ciRect)
                .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: mask])
        }
        if let body = masker.keptUnionMask(in: base, keptFaceRects: faceRects) {
            mask = body.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: mask])
                .cropped(to: extent)
        }

        // Soften the mask edge so the melt blends into the bokeh (aesthetic only — the face underneath is
        // already destroyed by the face obscure, so a soft melt edge is never a coverage hole).
        let feathered = mask.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: min(24.0, radius / 2)])
            .cropped(to: extent)

        // The bokeh: a clamped-extent Gaussian of the base (clamp first so the blur does not darken at the
        // border, then crop back).
        let melted = ciBase.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: extent)

        // Melt where the mask is white; keep the (face-obscured) base elsewhere.
        let composite = melted.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: ciBase,
            kCIInputMaskImageKey: feathered,
        ])
        return renderObscured(composite, from: extent)
    }
}
