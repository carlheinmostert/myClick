import CoreImage
import CoreGraphics
import Foundation

/// The fake DEPTH-OF-FIELD option renderer (Obscure Styles spec section 4.1 / section 8):
/// recognised (kept) people tack sharp via person-INSTANCE segmentation, everything else melted
/// into a lens-bokeh blur, and STRANGER HEADS obscured CONDITIONALLY — the founder-approved
/// conditional-anonymity rule (PROTOCOL.md section 7.12, superseding 7.10's "regardless of scene
/// blur radius"):
///
///   1. A stranger head whose LOCAL DoF blur already meets the per-head anonymity floor (deep
///      bokeh) is NOT style-obscured — it melts into the lens blur. A crisp style patch over an
///      already-dissolved face looks wrong and defeats the depth-of-field.
///   2. A stranger head too close to the focal/sharp plane (or too large for the blur to anonymise)
///      is still obscured, but BLENDED into the bokeh: the head is obscured on the CLEAN original
///      BEFORE the scene blur, so the same local blur carries over it and it sits softly in the
///      bokeh — never a crisp patch floating in soft blur. (PROTOCOL.md 7.12's "obscure before the
///      scene blur so the blur carries over it" arm.)
///   3. FAIL-CLOSED: a head is only melted on POSITIVE confirmation that the blur meets the floor
///      AND the head is off the sharp plane. Any head not confirmed melt-safe is obscured.
///
/// "Local DoF blur" in this flat-bokeh renderer: the scene Gaussian radius is uniform, so a stranger
/// head sitting in the blurred region is blurred by exactly that radius; only proximity to a kept
/// (sharp) subject can leave it partly sharp. The floor test is therefore `sceneRadius >= floor(faceWidth)`
/// and the sharp-plane test is geometric proximity to a kept FACE rect (see `classifyStrangerHeads`).
///
/// FAIL-CLOSED: any failure — no kept faces, instance segmentation failed, a CoreImage render
/// failure, or the pre-blur obscure pass failing — returns nil, and the caller treats the option as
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

    /// The soft focus-ramp width (px) at the kept-subject edge, matched to the scene blur — the band
    /// where the sharp subject bleeds into the bokeh. Named so `classifyStrangerHeads` can reuse the
    /// exact value the composite feathers with.
    static func focusRampRadius(sceneBlurRadius radius: Double) -> Double { min(24.0, radius / 2) }

    /// The fraction of a kept FACE's width, added to the focus ramp, that bounds the "focal/sharp
    /// plane" band around that face. A stranger head landing inside a kept face's band is treated as
    /// on the sharp plane and cannot be trusted to the bokeh alone (it may catch sharp pixels through
    /// the feather). Tuning only; the LOGIC it feeds is fail-closed either way.
    static let focalPlaneMarginFraction: Double = 0.25

    // MARK: kept-mask completion (a recognised person is ALL-sharp or ALL-melted, never half)

    /// How wide an interior hole (a seatbelt, a hand, an arm across a torso) the morphological CLOSE
    /// fills, as a fraction of the largest kept face's width; floored so tiny faces still close small
    /// holes. A partially-occluded recognised person otherwise renders half-in-focus (torso sharp,
    /// the rest melted) — the device-reported bug this completion fixes.
    static let keptMaskCloseFraction: Double = 0.30
    static let minKeptMaskCloseRadius: Double = 8
    /// A MODEST outward dilation that bridges small gaps at the silhouette edge. Kept small so the
    /// sharp region never balloons across a gap into an adjacent stranger (privacy — the stranger
    /// knockout below is the hard guarantee, this only keeps the growth gentle).
    static let keptMaskDilateFraction: Double = 0.06
    static let minKeptMaskDilateRadius: Double = 3

    /// Complete the kept-subject sharp mask so a recognised person renders ALL-sharp, never half, and
    /// GUARANTEE no stranger renders sharp. A morphological CLOSE (dilate-then-erode) fills interior
    /// holes without net outward growth; a modest dilation bridges edge gaps; then every stranger head
    /// region is KNOCKED BACK to black so a ragged or over-grown sharp mask can never surface a sharp
    /// stranger face (fail-closed privacy — PROTOCOL.md 7.12). `strangerRects` and `keptFaceRects` are
    /// top-left pixel rects; `imageHeight` flips them into CoreImage's bottom-left space.
    static func completeKeptMask(_ mask: CIImage, keptFaceRects: [CGRect], strangerRects: [CGRect],
                                 knockoutMargin: Double, extent: CGRect, imageHeight: CGFloat) -> CIImage {
        let maxKept = keptFaceRects.map { Double($0.width) }.max() ?? 0
        let closeR = max(maxKept * keptMaskCloseFraction, minKeptMaskCloseRadius)
        let dilateR = max(maxKept * keptMaskDilateFraction, minKeptMaskDilateRadius)
        var completed = mask.clampedToExtent()
            .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: closeR])   // dilate
            .applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: closeR])   // erode -> CLOSE
            .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: dilateR])  // modest dilation
            .cropped(to: extent)
        guard !strangerRects.isEmpty else { return completed }
        // Build a knockout mask: white everywhere, BLACK over every stranger head (expanded by the
        // knockout margin so the downstream feather ramp cannot bleed sharp pixels back into the face
        // core). Min-compositing forces those regions to black in the completed mask.
        var knockout = CIImage(color: .white).cropped(to: extent)
        for r in strangerRects {
            let m = knockoutMargin
            let expanded = r.insetBy(dx: -m, dy: -m)
            let ciRect = CGRect(x: expanded.minX, y: imageHeight - expanded.maxY,
                                width: expanded.width, height: expanded.height)
                .intersection(extent)
            guard !ciRect.isNull, ciRect.width > 0, ciRect.height > 0 else { continue }
            knockout = CIImage(color: .black).cropped(to: ciRect).composited(over: knockout)
        }
        completed = completed
            .applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: knockout])
            .cropped(to: extent)
        return completed
    }

    /// Partition stranger (hidden) head rects into `melt` — heads the DoF scene blur ALONE anonymises,
    /// which receive NO style obscure and dissolve into the bokeh — and `obscure` — heads that must
    /// still be obscured because the blur is too weak for the head's size OR the head sits on the
    /// focal/sharp plane. PURE (no image work) and FAIL-CLOSED: a head melts only on positive
    /// confirmation of BOTH conditions; anything else lands in `obscure`.
    static func classifyStrangerHeads(_ hidden: [CGRect], keptFaceRects: [CGRect],
                                      sceneBlurRadius radius: Double,
                                      focusRampRadius ramp: Double)
        -> (melt: [CGRect], obscure: [CGRect]) {
        var melt: [CGRect] = []
        var obscure: [CGRect] = []
        for head in hidden {
            let floor = StyleFill.dofAnonymityFloorRadius(faceWidth: Double(head.width))
            let blurMeetsFloor = radius >= floor
            let onSharpPlane = keptFaceRects.contains { kept in
                let margin = ramp + Double(kept.width) * focalPlaneMarginFraction
                return head.intersects(kept.insetBy(dx: -margin, dy: -margin))
            }
            if blurMeetsFloor && !onSharpPlane {
                melt.append(head)          // deep bokeh at this head — it melts, no style patch
            } else {
                obscure.append(head)       // weak blur or on the sharp plane — obscure (fail-closed)
            }
        }
        return (melt, obscure)
    }

    func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                quality: StyleFill.Quality) -> CGImage? {
        let keptRects = faces.filter { !$0.isHidden }.map(\.rect)
        guard !keptRects.isEmpty else { return nil }   // no recognised subject — nothing to focus on
        guard let mask = masker.keptUnionMask(in: original, keptFaceRects: keptRects) else {
            return nil                                 // segmentation failed — option unavailable
        }
        let extent = CGRect(x: 0, y: 0, width: original.width, height: original.height)
        let base = CIImage(cgImage: original)          // CLEAN original — the sharp kept-subject source
        let radius = Self.sceneBlurRadius(forLongestSide: max(original.width, original.height))
        let ramp = Self.focusRampRadius(sceneBlurRadius: radius)

        // Conditional-obscure decision (PROTOCOL.md 7.12). Only stranger heads the bokeh cannot
        // anonymise on their own are obscured; they are obscured on the CLEAN original BEFORE the
        // scene blur, so the same lens blur carries over them (blended, depth-matched — never a crisp
        // patch in soft bokeh). Heads with deep-enough local blur are left to melt into the bokeh.
        // FAIL-CLOSED: a nil obscure aborts the whole render (option unavailable, no clear leak).
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)
        let (_, obscureRects) = Self.classifyStrangerHeads(
            hiddenRects, keptFaceRects: keptRects, sceneBlurRadius: radius, focusRampRadius: ramp)
        let sceneSourceCG: CGImage
        if obscureRects.isEmpty {
            sceneSourceCG = original
        } else {
            guard let preObscured = obscurer.obscure(original, blurring: obscureRects,
                                                     style: style, quality: quality) else {
                return nil
            }
            sceneSourceCG = preObscured
        }

        // The lens look: a clamped-extent Gaussian of the scene source (clamp first so the blur
        // does not darken at the image border, then crop back — the featherOutward recipe). Where a
        // stranger head was pre-obscured above, the fill was destroyed BEFORE this blur, so it now
        // sits softly in the bokeh.
        let blurred = CIImage(cgImage: sceneSourceCG).clampedToExtent()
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

        // Complete the kept mask: a recognised person renders ALL-sharp (interior holes from a
        // seatbelt / hand / arm are filled, small edge gaps bridged), and every stranger head region
        // is knocked back to blurred so a ragged or over-grown sharp mask can never leak a sharp
        // stranger face (fail-closed privacy — PROTOCOL.md 7.12). Knockout is expanded by the focus
        // ramp so the feather below cannot bleed sharp pixels back into a stranger's face core.
        let completedMask = Self.completeKeptMask(
            fullMask, keptFaceRects: keptRects, strangerRects: hiddenRects,
            knockoutMargin: ramp, extent: extent, imageHeight: CGFloat(original.height))

        // Soften the subject mask's edge into a short focus ramp (the same `ramp` width the
        // classification uses as its sharp-plane band). AESTHETIC only — a soft edge on the KEPT
        // subjects is never a privacy hole (strangers' anonymity comes from the conditional obscure
        // baked into the scene source above, not from this mask), so `featherOutward`'s hard-core
        // machinery is deliberately NOT used: DoF wants a symmetric soft ramp, not an outward-only
        // coverage ramp.
        let feathered = completedMask.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: ramp])
            .cropped(to: extent)

        // Sharp subjects over the blurred scene — the same CIBlendWithMask composite the existing
        // obscurers use (white mask = foreground/sharp). Rendered through the shared heap-copy
        // helper so the burst-memory IOSurface discipline is inherited. Stranger heads that had to be
        // obscured were destroyed in the scene source BEFORE the blur, so they arrive here already
        // soft in the bokeh; heads with deep-enough local blur were never obscured and melt.
        let composite = base.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: blurred,
            kCIInputMaskImageKey: feathered,
        ])
        return renderObscured(composite, from: extent)
    }
}
