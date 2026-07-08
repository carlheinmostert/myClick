import CoreImage
import CoreGraphics
import Foundation

/// The fake DEPTH-OF-FIELD option renderer (Obscure Styles spec section 4.1 / section 8):
/// recognised (kept) people tack sharp via person-INSTANCE segmentation, everything else melted
/// into a lens-bokeh blur, and STRANGER HEADS additionally rendered at anonymity grade in the
/// photo's obscure style ON TOP of the scene blur — the normative floor of PROTOCOL.md
/// section 7.10 ("any treatment that melts a scene into a lens look additionally renders
/// anonymity-grade obscuring on every stranger head, regardless of the scene blur radius").
/// Compositing the styled heads AFTER the scene blur keeps the style crisp (a mosaic melted into
/// bokeh would read as a smudge again — the spec section 1 failure) and makes the floor
/// STRUCTURAL: the head fill can never be diluted by a gentle bokeh.
///
/// FAIL-CLOSED: any failure — no kept faces, instance segmentation failed, a CoreImage render
/// failure, or the styled-heads pass failing — returns nil, and the caller treats the option as
/// UNAVAILABLE for this photo (nothing rendered, nothing persisted, never a leak).
protocol DepthOfFieldRendering {
    /// Render `original` with the depth-of-field treatment for this face set: faces with
    /// `isHidden == false` anchor the sharp region; faces with `isHidden == true` are the
    /// stranger heads obscured at anonymity grade in `style` on top. nil on any failure.
    func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                quality: StyleFill.Quality) -> CGImage?
}

struct DepthOfFieldRenderer: DepthOfFieldRendering {
    let masker: any PersonInstanceMasking
    let obscurer: any ImageObscuring

    init(masker: any PersonInstanceMasking = PersonInstanceMasker(),
         obscurer: any ImageObscuring = SegmentationObscurer()) {
        self.masker = masker
        self.obscurer = obscurer
    }

    /// The scene (bokeh) blur radius, scaled with resolution so a 12 MP still and a small test
    /// image both read as a fast lens: ~42 px on a 4032-px photo, floored at 12. A NAMED tuning
    /// constant: spec section 8 leaves depth-falloff tuning open, and this flat radius is the v1
    /// "accept the impossibility" answer — every kept subject is equally sharp.
    static func sceneBlurRadius(forLongestSide side: Int) -> Double {
        max(12.0, Double(side) / 96.0)
    }

    func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                quality: StyleFill.Quality) -> CGImage? {
        let keptRects = faces.filter { !$0.isHidden }.map(\.rect)
        guard !keptRects.isEmpty else { return nil }   // no recognised subject — nothing to focus on
        guard let mask = masker.keptUnionMask(in: original, keptFaceRects: keptRects) else {
            return nil                                 // segmentation failed — option unavailable
        }
        let extent = CGRect(x: 0, y: 0, width: original.width, height: original.height)
        let base = CIImage(cgImage: original)
        let radius = Self.sceneBlurRadius(forLongestSide: max(original.width, original.height))

        // The lens look: a clamped-extent Gaussian of the whole scene (clamp first so the blur
        // does not darken at the image border, then crop back — the featherOutward recipe).
        let blurred = base.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: extent)

        // Normalise the mask onto an opaque black full-extent canvas BEFORE feathering. The real
        // masker already returns full extent, but the protocol admits any implementation and a
        // partial-extent mask fed to `clampedToExtent()` would smear its edge colour (white!)
        // across the whole canvas — everything sharp, nothing blurred. Max-compositing over black
        // makes the fail mode impossible regardless of the masker (defensive, not decorative).
        let blackCanvas = CIImage(color: CIColor.black).cropped(to: extent)
        let fullMask = mask
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: blackCanvas])
            .cropped(to: extent)

        // Soften the subject mask's edge into a short focus ramp. AESTHETIC only — a soft edge on
        // the KEPT subjects is never a privacy hole (strangers' anonymity comes from the styled-
        // heads pass below, not from this mask), so `featherOutward`'s hard-core machinery is
        // deliberately NOT used: DoF wants a symmetric soft ramp, not an outward-only coverage
        // ramp.
        let feathered = fullMask.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: min(24.0, radius / 2)])
            .cropped(to: extent)

        // Sharp subjects over the blurred scene — the same CIBlendWithMask composite the existing
        // obscurers use (white mask = foreground/sharp). Rendered through the shared heap-copy
        // helper so the burst-memory IOSurface discipline is inherited.
        let composite = base.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: blurred,
            kCIInputMaskImageKey: feathered,
        ])
        guard let dofBase = renderObscured(composite, from: extent) else { return nil }

        // PROTOCOL.md section 7.10 floor: stranger heads at anonymity grade, composited AFTER the
        // scene blur. The obscurer segments the already-bokeh'd base — acceptable because its head
        // mask unions the coverage ellipse, so head coverage holds even if the blurred silhouette
        // contributes nothing (fail-closed by construction, unchanged).
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)
        guard !hiddenRects.isEmpty else { return dofBase }
        return obscurer.obscure(dofBase, blurring: hiddenRects, style: style, quality: quality)
    }
}
