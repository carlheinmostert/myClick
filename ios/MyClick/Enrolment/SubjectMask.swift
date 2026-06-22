// MyClick/Enrolment/SubjectMask.swift
import CoreImage
import CoreGraphics
import RecognitionKit

/// Subject-only masking for enrolment (spec §10's b2 contract; PROTOCOL §4.1/§4.8). ONE mask, three
/// surfaces: the live enrolment preview, the retained review snapshots, and the persisted sidecar
/// context crops all composite the SAME way — a full-frame Gaussian blur with the SHARP subject
/// region (the locked subject's face box expanded by `EnrolmentModel.subjectRegionMargin`) blended
/// back over it through a feathered edge. Box-based in slice 1; person-mask segmentation replaces
/// the box region when it lands (the dials and compositing model stay).
///
/// Fail-closed by construction: the feather ramps INWARD from the region's edge, so no pixel
/// outside the subject region is ever sharper than the full-frame blur — a bystander at the
/// region's boundary is fully blurred, and the softness cost lands inside the subject's own margin.

/// Pure geometry for the subject mask — static and unit-tested, no CoreImage.
enum SubjectMaskGeometry {

    /// The SHARP subject region: `faceBox` expanded by `margin` of its own size on each side,
    /// clamped inside `bounds`, integral. Returns null-rect when the clamp leaves nothing.
    static func subjectRegion(faceBox: CGRect, margin: CGFloat, within bounds: CGRect) -> CGRect {
        expandedAndClamped(faceBox: faceBox, margin: margin, within: bounds)
    }

    /// The wider CONTEXT crop around a face: `faceBox` expanded by `margin` (the review-context
    /// knob) on each side, clamped to the frame, integral. The box the snapshot/sidecar image is
    /// cropped to.
    static func contextRect(faceBox: CGRect, margin: CGFloat, within bounds: CGRect) -> CGRect {
        expandedAndClamped(faceBox: faceBox, margin: margin, within: bounds)
    }

    private static func expandedAndClamped(faceBox: CGRect, margin: CGFloat, within bounds: CGRect) -> CGRect {
        let expanded = faceBox.insetBy(dx: -faceBox.width * margin, dy: -faceBox.height * margin)
        return expanded.intersection(bounds).integral
    }

    /// The aligned matcher-crop extent for a face box, in FRAME coordinates: the square-margin box
    /// `FaceAlignment` uses as its fallback (`faceBox` expanded by `FaceAlignment.marginFraction`,
    /// squared about the face centre, clamped to the frame). A faithful APPROXIMATION of the
    /// aligned-crop region — landmark alignment may rotate/scale the actual crop slightly. Computed
    /// HERE, where the crop is made, so RecognitionKit's alignment stays untouched.
    static func matcherRect(faceBox: CGRect, within bounds: CGRect, marginFraction: CGFloat) -> CGRect {
        let expanded = faceBox.insetBy(dx: -faceBox.width * marginFraction,
                                       dy: -faceBox.height * marginFraction)
        let side = max(expanded.width, expanded.height)
        let square = CGRect(x: expanded.midX - side / 2, y: expanded.midY - side / 2,
                            width: side, height: side)
        return square.intersection(bounds)
    }

    /// The feather band width, in pixels, for a sharp region: `edgeFeather` x the region's larger
    /// side. Proportional rather than fixed so the soft edge reads the same on a close-up face and
    /// a 1-2m orbit face.
    static func featherWidth(for region: CGRect, edgeFeather: CGFloat) -> CGFloat {
        max(region.width, region.height) * edgeFeather
    }
}

/// One masked context crop, ready for the review snapshot and the sidecar: the wider face-local
/// context with everything outside the subject's expanded box blurred (the §10 mask), plus the
/// matcher-crop extent in the image's OWN pixel coordinates (top-left origin).
struct SubjectMaskedContext {
    let image: CGImage
    let matcherRect: CGRect
}

/// CoreImage compositor for the subject-only blur. Performance contract (spec §10 / #193): per
/// frame it builds ONE chained CI graph on the already-downscaled preview image and renders once;
/// the feathered-rect mask is rendered ONE time at a canonical size and per-frame work only
/// translates/scales that cached mask — no per-frame mask blur, no allocations beyond the lazy CI
/// graph nodes. Not thread-confined state-wise (everything mutable is built in init); safe to call
/// from the camera queue and the teach path alike.
final class SubjectBlurCompositor {

    /// One shared CIContext (Apple's guidance: create once, reuse). `.workingColorSpace: NSNull()`
    /// matches the obscurers so no working-colour-space conversion shifts pixels.
    // `.cacheIntermediates: false` (burst CoreImage leak fix): one-shot mask renders reuse nothing, so the
    // default intermediate cache only accumulates — part of the ~2 GB "CoreImage" pile the device VM breakdown
    // named. Disable it; nothing here benefits from caching.
    private static let ciContext = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    /// Canonical mask side. The cached mask is rendered once at this size and scaled to each
    /// frame's subject region; 512 keeps the scaled feather smooth at preview resolutions.
    private static let canonicalSide: CGFloat = 512

    private let blurRadius: Double
    private let edgeFeather: CGFloat
    /// The cached feathered-rect mask (white plateau ramping to black AT the canonical edge),
    /// rendered ONCE in init. nil only if the one-time render failed — then every composite fails
    /// closed to the full-frame blur (a missing mask may never reveal a sharp frame).
    private let cachedMask: CIImage?

    init(blurRadius: Double = EnrolmentModel.subjectBlurRadius,
         edgeFeather: CGFloat = EnrolmentModel.subjectEdgeFeather) {
        self.blurRadius = blurRadius
        self.edgeFeather = edgeFeather
        self.cachedMask = Self.makeFeatheredMask(side: Self.canonicalSide, edgeFeather: edgeFeather)
    }

    /// Render the canonical feathered mask once: a white rectangle inset by the feather band,
    /// Gaussian-blurred so the white-to-black ramp completes INSIDE the canonical bounds (inward
    /// feather — fail-closed: scaled onto a subject region, nothing outside the region reads
    /// sharper than the blur). Rendered to a CGImage so per-frame use is a pure affine transform.
    private static func makeFeatheredMask(side: CGFloat, edgeFeather: CGFloat) -> CIImage? {
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let band = side * edgeFeather
        let plateau = extent.insetBy(dx: band, dy: band)
        let mask = CIImage(color: .white)
            .cropped(to: plateau)
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: band / 2])
            .cropped(to: extent)
        guard let rendered = ciContext.createCGImage(mask, from: extent) else { return nil }
        return CIImage(cgImage: rendered)
    }

    /// Composite one frame: full-frame Gaussian blur, with `sharpRegion` (top-left-origin pixel
    /// coords) blended back sharp through the cached feathered edge. Pass nil to blur the WHOLE
    /// frame (no lock / lock lost past grace — fail-closed). Returns nil only when the final render
    /// fails; the caller must then keep showing the previous (already-safe) output, never the
    /// sharp input.
    func composite(frame: CGImage, sharpRegion: CGRect?) -> CGImage? {
        let extent = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
        let base = CIImage(cgImage: frame)
        let blurred = base.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
            .cropped(to: extent)

        let region = sharpRegion?.intersection(extent) ?? .null
        guard !region.isNull, !region.isEmpty, let cachedMask else {
            // No subject region (or no usable mask): the whole frame blurs. Fail-closed.
            return Self.ciContext.createCGImage(blurred, from: extent)
        }

        // Scale + translate the cached mask onto the subject region. CoreImage is bottom-left
        // origin; the region is top-left — flip Y once.
        let ciRegion = CGRect(x: region.minX, y: extent.height - region.maxY,
                              width: region.width, height: region.height)
        let transform = CGAffineTransform(translationX: ciRegion.minX, y: ciRegion.minY)
            .scaledBy(x: ciRegion.width / Self.canonicalSide,
                      y: ciRegion.height / Self.canonicalSide)
        let mask = cachedMask.transformed(by: transform)

        // White mask = the sharp original; everywhere else (including outside the mask's extent,
        // which CoreImage reads as black) = the blur. One graph, one render.
        let composited = base.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: blurred,
            kCIInputMaskImageKey: mask,
        ])
        return Self.ciContext.createCGImage(composited, from: extent)
    }

    /// Build the MASKED context crop for one captured face: crop the frame to the wider context
    /// box, blur everything outside the subject's expanded box (feathered, inward), and report the
    /// matcher-crop extent in the crop's own pixel space. This is the one image the review
    /// snapshot shows and the sidecar seals (spec §16/§17; PROTOCOL §4.8) — the unmasked context
    /// never outlives this call.
    ///
    /// The sharp region is the subject region UNIONED with the matcher rect: §4.8's re-embedding
    /// use reads the matcherRect region from the stored image, so the aligned crop must stay sharp
    /// structurally — regardless of where the `subjectRegionMargin` dial lands.
    func maskedContext(frame: CGImage, faceBox: CGRect) -> SubjectMaskedContext? {
        let bounds = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
        let context = SubjectMaskGeometry.contextRect(faceBox: faceBox,
                                                      margin: EnrolmentModel.reviewContextMargin,
                                                      within: bounds)
        guard !context.isEmpty, let crop = frame.cropping(to: context) else { return nil }

        let matcher = SubjectMaskGeometry.matcherRect(faceBox: faceBox, within: bounds,
                                                      marginFraction: FaceAlignment.marginFraction)
            .offsetBy(dx: -context.minX, dy: -context.minY)
        let subject = SubjectMaskGeometry.subjectRegion(faceBox: faceBox,
                                                        margin: EnrolmentModel.subjectRegionMargin,
                                                        within: bounds)
            .offsetBy(dx: -context.minX, dy: -context.minY)
        let sharp = subject.isNull ? matcher : subject.union(matcher)

        guard let masked = composite(frame: crop, sharpRegion: sharp) else { return nil }
        return SubjectMaskedContext(image: masked, matcherRect: matcher)
    }
}
