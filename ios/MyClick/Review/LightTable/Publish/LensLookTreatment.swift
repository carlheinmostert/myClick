import CoreGraphics
import CoreImage

// MARK: - LensLookTreatment — the "LIQUID GLASS" look for an ACTIVE destination lens (2026-07-08)
//
// FOUNDER PIVOT (build 1526 device review): the shipped treatment (a gentle CIBumpDistortion + CIVignette +
// a white glass-rim border) read as TOO SUBTLE, and the border read as generic UI. The chosen direction is
// LIQUID GLASS — the active-lens photo should unmistakably look like it is sitting under rippling liquid
// glass. This pixel treatment supplies two of the three cues:
//   1. RIPPLING REFRACTION — a soft caustic-ish displacement map (random noise blurred to broad blobs)
//      drives `CIDisplacementDistortion`, so the photo visibly ripples/refracts. Tuned MODERATE: a "peek",
//      not destruction — faces stay readable.
//   2. BRIGHTNESS + SATURATION LIFT — a subtle `CIColorControls` pass (brightness +, saturation up) is the
//      "lit from within" glass cue.
// The third cue — a slow, diagonal SPECULAR SHEEN sweeping across the plate — is ANIMATED and therefore
// lives in the VIEW layer (`LensSheenOverlay` in LightTableView, a `TimelineView`-driven moving highlight,
// with the real SwiftUI `glassEffect` confined to the streak on iOS 26). There is NO border/rim any more.
// This type is only the still pixel treatment, kept pure so it is unit-testable without SwiftUI.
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

    /// CIDisplacementDistortion scale as a fraction of the image's min dimension — the ripple AMPLITUDE.
    /// Moderate so the photo clearly refracts while faces stay readable (a peek, not destruction).
    static let displacementFraction: CGFloat = 0.025
    /// Gaussian-blur radius of the random displacement map, as a fraction of the min dimension — larger =
    /// broader, more liquid blobs (vs a grainy per-pixel jitter).
    static let noiseBlurFraction: CGFloat = 0.05
    /// CIColorControls brightness lift — the "lit from within" glass glow (subtle).
    static let brightnessLift: CGFloat = 0.05
    /// CIColorControls saturation lift (1.0 = unchanged) — a gentle vividness bump.
    static let saturationLift: CGFloat = 1.15

    /// Dedicated context for the one-off treatment render (same option as the capture decode context —
    /// intermediates are useless for a single pass).
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// The treatment gate: a treated copy exists ONLY when a lens render is present. No lens active
    /// (`lens == nil`) → no treatment, by construction — the base "As Taken" view is never treated. This is
    /// the pure, testable expression of "the liquid-glass look is active only when a lens is active".
    static func treatment(for lens: CGImage?) -> CGImage? {
        guard let lens else { return nil }
        return apply(to: lens)
    }

    /// Produce the treated presentation copy of `image`: rippling refraction + brightness/saturation lift,
    /// same pixel dimensions as the input. Returns nil if CoreImage fails (caller shows the untreated
    /// render). The input `CGImage` is never mutated — CoreImage reads it and renders a NEW image.
    static func apply(to image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        let extent = input.extent
        let minDimension = min(extent.width, extent.height)
        guard minDimension > 0 else { return nil }

        // 1. RIPPLING REFRACTION. Build a soft caustic-ish displacement map: infinite random noise blurred
        //    to broad blobs, then cropped to the image extent. Its R/G channels drive per-pixel displacement
        //    so the photo ripples like it is under moving liquid glass.
        guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return nil }
        let blurRadius = max(1, minDimension * noiseBlurFraction)
        guard let softNoise = CIFilter(name: "CIGaussianBlur", parameters: [
            kCIInputImageKey: noise,
            kCIInputRadiusKey: blurRadius,
        ])?.outputImage?.cropped(to: extent) else { return nil }

        guard let rippled = CIFilter(name: "CIDisplacementDistortion", parameters: [
            kCIInputImageKey: input,
            "inputDisplacementImage": softNoise,
            kCIInputScaleKey: minDimension * displacementFraction,
        ])?.outputImage else { return nil }

        // 2. BRIGHTNESS + SATURATION LIFT — the glass "glow". Crop back to the source extent first: the
        //    displacement can nudge the extent outward, and the output must be the FRAME, pixel-for-pixel.
        guard let lifted = CIFilter(name: "CIColorControls", parameters: [
            kCIInputImageKey: rippled.cropped(to: extent),
            kCIInputBrightnessKey: brightnessLift,
            kCIInputSaturationKey: saturationLift,
        ])?.outputImage else { return nil }

        return context.createCGImage(lifted.cropped(to: extent), from: extent)
    }
}
