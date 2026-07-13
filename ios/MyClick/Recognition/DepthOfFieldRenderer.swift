import CoreImage
import CoreGraphics
import Foundation
import os

/// Outcome of a DoF render: the image plus which quality tier actually burned
/// (Mode A depth-guided vs segmentation). Provenance reads `tier` for `dofTier`.
struct DoFRenderOutcome {
    let image: CGImage
    let tier: CaptureDepthMap.Tier
}

/// The fake DEPTH-OF-FIELD option renderer (Obscure Styles spec section 4.1 / section 8 +
/// Mode A depth-guided tier addendum 2026-07-09):
/// recognised (kept) people tack sharp via person-INSTANCE segmentation, everything else melted
/// into a lens-bokeh blur, and STRANGER HEADS obscured CONDITIONALLY — PROTOCOL.md section 7.12.
///
/// Quality tiers:
///   - **Depth-guided** (Mode A): validated `CaptureDepthMap` drives variable blur amount outside
///     the kept-instance mask. Instance mask still answers who is sharp; depth never expands it.
///   - **Segmentation** (default / Mode B / fail-closed): flat Gaussian outside the kept mask.
///
/// FAIL-CLOSED: no kept faces, instance segmentation failed, or pre-blur obscure failure → nil
/// (option unavailable). Missing/bad depth → segmentation tier (never a half-broken hybrid).
protocol DepthOfFieldRendering {
    /// Render with optional Mode A capture depth. `depthMap` nil / invalid → segmentation tier.
    ///
    /// `faceOnlyStrangerRects` are the face rects of strangers the photographer Refine-SHARPENED to face-only
    /// (ADR-0039): their BODY is traced sharp into the composition while their HEAD stays knocked out of the
    /// sharp region and obscured. Empty (the default via the convenience overloads) = today's behaviour.
    func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                quality: StyleFill.Quality, depthMap: CaptureDepthMap?,
                faceOnlyStrangerRects: [CGRect]) -> DoFRenderOutcome?
}

extension DepthOfFieldRendering {
    /// Convenience: render with depth but no refined strangers (the common path before the two-way brush).
    func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                quality: StyleFill.Quality, depthMap: CaptureDepthMap?) -> DoFRenderOutcome? {
        render(original: original, faces: faces, style: style, quality: quality, depthMap: depthMap,
               faceOnlyStrangerRects: [])
    }

    /// Convenience for callers that ignore tier (tests / legacy).
    func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                quality: StyleFill.Quality) -> CGImage? {
        render(original: original, faces: faces, style: style, quality: quality, depthMap: nil,
               faceOnlyStrangerRects: [])?.image
    }
}

struct DepthOfFieldRenderer: DepthOfFieldRendering {
    let masker: any PersonInstanceMasking
    let obscurer: any ImageObscuring

    init(masker: any PersonInstanceMasking = PersonInstanceMasker(),
         obscurer: any ImageObscuring = SegmentationObscurer()) {
        self.masker = masker
        self.obscurer = obscurer
    }

    private static let log = Logger(subsystem: "camera.myclick", category: "DepthOfFieldRenderer")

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

    /// Pure tier selection (design §5 / §7). Depth-guided only when the map is valid AND matches
    /// the upright original size. Otherwise segmentation — never a hybrid.
    static func selectTier(depthMap: CaptureDepthMap?, imageSize: CGSize) -> CaptureDepthMap.Tier {
        guard let depthMap, depthMap.isValid, depthMap.matchesImageSize(imageSize) else {
            return .segmentation
        }
        return .depthGuided
    }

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
    ///
    /// When `localRadii` is provided (depth-guided tier), each head uses its own depth-derived radius
    /// instead of the flat `sceneBlurRadius`. A missing local radius fails closed to obscure.
    ///
    /// `faceOnlyRefinedRects` are the heads of strangers the photographer Refine-SHARPENED to face-only
    /// (ADR-0039 §6). Their BODY is now traced sharp on the focal plane, so their head is ALWAYS obscured with
    /// an explicit style patch — never trusted to the bokeh alone (the stronger fail-closed arm). A refined head
    /// can never land in `melt`, regardless of blur strength.
    static func classifyStrangerHeads(_ hidden: [CGRect], keptFaceRects: [CGRect],
                                      sceneBlurRadius radius: Double,
                                      focusRampRadius ramp: Double,
                                      localRadii: [Double?]? = nil,
                                      faceOnlyRefinedRects: [CGRect] = [])
        -> (melt: [CGRect], obscure: [CGRect]) {
        var melt: [CGRect] = []
        var obscure: [CGRect] = []
        for (i, head) in hidden.enumerated() {
            // Face-only-refined stranger: body sharp on the focal plane -> head ALWAYS gets the explicit style
            // patch (fail-closed, never the bokeh alone). This is the "face stays mosaic'd" half of the refine.
            if faceOnlyRefinedRects.contains(where: { $0 == head }) {
                obscure.append(head)
                continue
            }
            let floor = StyleFill.dofAnonymityFloorRadius(faceWidth: Double(head.width))
            // Depth-guided: missing local radius fails closed to obscure. Segmentation: flat radius.
            let blurMeetsFloor: Bool
            if let localRadii {
                guard i < localRadii.count, let local = localRadii[i] else {
                    obscure.append(head)
                    continue
                }
                blurMeetsFloor = local >= floor
            } else {
                blurMeetsFloor = radius >= floor
            }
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
                quality: StyleFill.Quality, depthMap: CaptureDepthMap?,
                faceOnlyStrangerRects: [CGRect]) -> DoFRenderOutcome? {
        let keptRects = faces.filter { !$0.isHidden }.map(\.rect)
        guard !keptRects.isEmpty else { return nil }   // no recognised subject — nothing to focus on
        // ADR-0039 §6: a face-only-refined stranger's BODY is traced sharp too. Add their face rects to the
        // masker's kept set so instance segmentation traces their body into the sharp region; their HEAD stays
        // in `hiddenRects` below — knocked out of the sharp mask + obscured — so only the body returns, never
        // the face. The recognised `keptRects` still anchors every OTHER decision (knockout margin, focal
        // plane, depth focal rects); refined strangers only ever GROW the sharp region over a body.
        let bodyRectsForMask = keptRects + faceOnlyStrangerRects
        guard let mask = masker.keptUnionMask(in: original, keptFaceRects: bodyRectsForMask) else {
            return nil                                 // segmentation failed — option unavailable
        }
        let imageSize = CGSize(width: original.width, height: original.height)
        let extent = CGRect(origin: .zero, size: imageSize)
        let base = CIImage(cgImage: original)          // CLEAN original — the sharp kept-subject source
        let radius = Self.sceneBlurRadius(forLongestSide: max(original.width, original.height))
        let ramp = Self.focusRampRadius(sceneBlurRadius: radius)
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)

        var tier = Self.selectTier(depthMap: depthMap, imageSize: imageSize)
        var localRadii: [Double?]? = nil
        if tier == .depthGuided, let depthMap {
            localRadii = hiddenRects.map {
                depthMap.localBlurRadius(at: $0, focalRects: keptRects, maxRadius: radius)
            }
        }

        // Conditional-obscure decision (PROTOCOL.md 7.12). Depth-guided uses per-head local radii. Every
        // face-only-refined stranger head is FORCE-obscured (its body is now sharp — ADR-0039 §6).
        let (_, obscureRects) = Self.classifyStrangerHeads(
            hiddenRects, keptFaceRects: keptRects, sceneBlurRadius: radius, focusRampRadius: ramp,
            localRadii: localRadii, faceOnlyRefinedRects: faceOnlyStrangerRects)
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

        // Scene blur: depth-guided variable blur, or flat Gaussian. Depth path failure → seg tier.
        let blurred: CIImage
        if tier == .depthGuided, let depthMap,
           let depthBlur = Self.depthGuidedBlur(sceneSource: CIImage(cgImage: sceneSourceCG),
                                                depthMap: depthMap, keptRects: keptRects,
                                                maxRadius: radius, extent: extent) {
            blurred = depthBlur
        } else {
            if tier == .depthGuided {
                Self.log.error("depth-guided blur failed — falling back to segmentation DoF")
                tier = .segmentation
            }
            blurred = CIImage(cgImage: sceneSourceCG).clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: extent)
        }

        // Normalise the mask onto an opaque black full-extent canvas BEFORE feathering.
        let blackCanvas = CIImage(color: CIColor.black).cropped(to: extent)
        let fullMask = mask
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: blackCanvas])
            .cropped(to: extent)

        // Complete the kept mask (PROTOCOL.md 7.12) — instance mask wins; depth never expands sharp set.
        let completedMask = Self.completeKeptMask(
            fullMask, keptFaceRects: keptRects, strangerRects: hiddenRects,
            knockoutMargin: ramp, extent: extent, imageHeight: CGFloat(original.height))

        let feathered = completedMask.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: ramp])
            .cropped(to: extent)

        let composite = base.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: blurred,
            kCIInputMaskImageKey: feathered,
        ])
        guard let image = renderObscured(composite, from: extent) else { return nil }
        return DoFRenderOutcome(image: image, tier: tier)
    }

    /// Variable blur from depth via `CIMaskedVariableBlur`. Greyscale mask = blur amount (white =
    /// max radius). Kept-subject sharpness still comes from the instance-mask composite above —
    /// this only grades the melted region. nil on any failure (caller falls back to flat Gaussian).
    static func depthGuidedBlur(sceneSource: CIImage, depthMap: CaptureDepthMap,
                                keptRects: [CGRect], maxRadius: Double,
                                extent: CGRect) -> CIImage? {
        guard let blurMask = depthMap.blurMaskCIImage(focalRects: keptRects, extent: extent) else {
            return nil
        }
        let blurred = sceneSource.clampedToExtent()
            .applyingFilter("CIMaskedVariableBlur", parameters: [
                kCIInputRadiusKey: maxRadius,
                "inputMask": blurMask,
            ])
            .cropped(to: extent)
        return blurred
    }
}
