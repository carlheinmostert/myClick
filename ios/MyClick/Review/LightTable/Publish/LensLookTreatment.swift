import CoreGraphics
import CoreImage

// MARK: - LensLookTreatment — the "photo under glass" look for an ACTIVE destination lens (2026-07-08)
//
// FOUNDER PIVOT (build 1525 feedback): the lens state renders ON THE PHOTO, not on the chips. Lensing is a
// temporary peek — "who does this Click see?" — so the displayed lens preview is visibly TREATED like a
// photo viewed through a lens: a gentle centre magnification with edge falloff (CIBumpDistortion) plus a
// faint vignette (CIVignette). The bright specular rim around the photo frame is the VIEW layer's job
// (`LensRimOverlay` in LightTableView) — this type is only the pixel treatment, kept pure so it is
// unit-testable without SwiftUI.
//
// PREVIEW-ONLY — THE HARD LINE. This treatment is applied at PRESENTATION time, in `LensedCentrePicture`,
// to the render it is about to draw. It is NEVER applied to anything the publish path consumes:
//   - the SEALED/PUBLISHED bytes come from `EncryptedPocketStore.sealableReviewedCopy` +
//     `StreamSharedCopy.build` (SupabaseStreamRelayApiClient) — a pipeline that never reads the lens
//     engine's cache, let alone the view's treated copy;
//   - the `DestinationLensEngine` cache itself stays UNTREATED — the treated image lives only in
//     `LensedCentrePicture` view state, derived from (and keyed to) the engine's completed render.
// `LensLookTreatmentTests` pins both the treatment behaviour and the sealed-bytes-untreated invariant.
//
// COSMETIC FAIL-SOFT (deliberate, not a silent fallback on a load-bearing feature): if CoreImage cannot
// produce the treated image, the caller shows the UNTREATED lens render — the pixels that matter (the
// destination's fail-closed re-blur) are already correct; only the lens-look garnish is skipped. The corner
// "Lens: <Click>" label still marks the state.
enum LensLookTreatment {

    // MARK: Tuning (first cut — sim-screenshot rough tune; the FEEL is device-only truth)

    /// CIBumpDistortion scale — "clearly present but not cartoonish" (brief: 0.08–0.15).
    static let bumpScale: CGFloat = 0.12
    /// CIBumpDistortion radius as a fraction of the image's min dimension (brief: ~0.8x).
    static let bumpRadiusFraction: CGFloat = 0.8
    /// CIVignette intensity — faint (range 0–1).
    static let vignetteIntensity: CGFloat = 0.5
    /// CIVignette radius (range 0–2) — wide, so the darkening hugs the corners.
    static let vignetteRadius: CGFloat = 1.7

    /// Dedicated context for the one-off treatment render (same option as the capture decode context —
    /// intermediates are useless for a single pass).
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// Produce the treated presentation copy of `image`: centre bump + faint vignette, same pixel
    /// dimensions as the input. Returns nil if CoreImage fails (caller shows the untreated render).
    /// The input `CGImage` is never mutated — CoreImage reads it and renders a NEW image.
    static func apply(to image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        let extent = input.extent
        let minDimension = min(extent.width, extent.height)
        guard minDimension > 0 else { return nil }

        guard let bumped = CIFilter(name: "CIBumpDistortion", parameters: [
            kCIInputImageKey: input,
            kCIInputCenterKey: CIVector(x: extent.midX, y: extent.midY),
            kCIInputRadiusKey: minDimension * bumpRadiusFraction,
            kCIInputScaleKey: bumpScale,
        ])?.outputImage else { return nil }

        guard let vignetted = CIFilter(name: "CIVignette", parameters: [
            // Crop back to the source extent first — the bump can nudge the extent outward, and the
            // vignette must be centred on the FRAME, not the distorted extent.
            kCIInputImageKey: bumped.cropped(to: extent),
            kCIInputIntensityKey: vignetteIntensity,
            kCIInputRadiusKey: vignetteRadius,
        ])?.outputImage else { return nil }

        return context.createCGImage(vignetted.cropped(to: extent), from: extent)
    }
}
