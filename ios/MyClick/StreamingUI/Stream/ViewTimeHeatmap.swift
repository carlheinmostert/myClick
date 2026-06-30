import SwiftUI

// MARK: - ViewTimeHeatmap — black-to-HOT attention ramp, PURE-ABSOLUTE saturating curve (single configurable hue)
//
// The Timeline Spine's heatmap is a ViewTime ATTENTION map, not a binary seen/unseen strip. A single hue
// (the `hotColour`, currently RED) carries it: a NEVER-viewed photo is BLACK; the more SECONDS you have spent
// on a photo, the brighter it glows against the dark Stream UI — attention literally lights up on the strip.
//
// PURE ABSOLUTE (the tuner's locked model — device == what Carl dialed on the off-device tuner):
//   A photo's colour depends ONLY on its own seconds, never on the stream's peak. (There is no relative
//   re-normalisation in the colour mapping. A relative `spinePeak` may still be computed elsewhere for other
//   purposes, but the COLOUR is purely a function of the photo's own seconds.)
//
//   intensity(s) = (s <= 0) ? 0 : 1 - exp(-s / tau)      // tau = fullyHotSeconds / 2.303
//   shaped       = pow(intensity, gamma)                  // gamma steepens the low end (keeps glances dark)
//   lift         = floor + (1 - floor) * shaped           // 0..1, a small floor so a real view is visible
//   rgb          = hotColour * lift                        // black at s = 0, full hotColour at saturation
//
// ZOOMED-OUT buckets: a bucket's mark is the curve applied to the MAX (hottest member's) SECONDS of its
//   member photos (`StreamViewModel.spineMarks` takes the max via `ViewTimeHeatmap.bucketMax`, THEN feeds
//   those seconds here) — so a bucket holding one heavily-viewed photo glows full red instead of being washed
//   out by dilution. A bucket of [44s, 0s, 0s, …] reads like 44s (hot), not ~2s (near-black). DISPLAY-COLOUR
//   only — the per-photo ViewTime accrual / split is unchanged.
//
// PRIVACY: this is a DISPLAY mapping only — a pure on-device projection of the on-device ViewTime field. It
//   never reads or writes a server seam; the stored `viewTime`, flush, sync posture, and EXIF/XMP are
//   UNCHANGED (no migration, no PROTOCOL change).
enum ViewTimeHeatmap {

    // MARK: Tunables (ADR-0022 §7 on-device dials — the tuner's locked values, trivially tweakable)

    /// The single HOT colour the ramp climbs toward (black → hotColour). RED, per the off-device tuner.
    static let hotColour = (r: 1.0, g: 0.0, b: 0.0)
    /// The seconds at which a photo reads NEAR-MAX brightness on its own (absolute anchor). `tau` is derived so
    /// `intensity(fullyHotSeconds) ≈ 0.9`. The headline human dial — UNIFIED with the heart's keep threshold
    /// (Heart Slice A): "fully hot" == "heart full" == the keep threshold is ONE number,
    /// `StreamSettings.keepThresholdSeconds`. Tuning that single setting moves both the heatmap saturation point
    /// and the heart-full point together. (Was a local `29`; now the shared 30-default dial.)
    static var fullyHotSeconds: Double { StreamSettings.keepThresholdSeconds }
    /// The ramp shaping exponent. Steepens the low end so brief glances stay dark (high contrast) and a real
    /// dwell lights up.
    static let gamma: Double = 2.45
    /// The brightness floor a JUST-viewed photo lifts to once it has any non-trivial shaped intensity — a small
    /// pedestal so a real (if short) view is visible against black, while 0 seconds stays pure black.
    static let floor: Double = 0.23

    /// `tau` for the absolute saturating curve, derived from `fullyHotSeconds` so ~fullyHotSeconds reads ~0.9.
    /// (2.303 ≈ ln(10); `1 - exp(-fullyHotSeconds/tau) = 1 - exp(-2.303) ≈ 0.9`.)
    private static var tau: Double { fullyHotSeconds / 2.303 }

    // MARK: Intensity (PURE absolute saturating curve, 0...1)

    /// The mark's raw saturating intensity (0...1) for a photo at `value` seconds — PURE absolute, independent
    /// of any peer photo. A `value <= 0` (never viewed) is 0 (black). This is the `1 - exp(-s/tau)` base BEFORE
    /// the gamma + floor lift (those live in `lift(value:)` / `color`).
    ///
    /// `peak` is accepted for source compatibility with the call sites (and so a future relative mode is a
    /// one-line change) but is IGNORED — the tuner's model is pure-absolute, so the colour depends only on the
    /// photo's own seconds.
    static func intensity(value: Double, peak: Double = 0) -> Double {
        guard value > 0 else { return 0 }
        return 1 - exp(-value / tau)
    }

    /// The shaped + floored brightness lift (0...1) the colour is scaled by: `floor + (1-floor)*pow(int, gamma)`
    /// for a viewed photo, and exactly 0 for a never-viewed (so black stays black, the floor never lifts an
    /// unviewed mark off the floor of pure black). Exposed so the glow can read the same lift the colour uses.
    static func lift(value: Double, gamma: Double = ViewTimeHeatmap.gamma) -> Double {
        let i = intensity(value: value)
        guard i > 0 else { return 0 }
        let shaped = pow(i, gamma)
        return floor + (1 - floor) * shaped
    }

    /// The bucket's AVERAGE SECONDS of the photos it covers. An empty bucket is 0. Kept for callers that want
    /// the mean (and for its existing tests); the spine mark colour now uses `bucketMax` instead — see below.
    static func bucketAverage(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    /// The bucket's projected ViewTime for the SPINE-MARK COLOUR (build 1023) = the MAX (hottest member's)
    /// SECONDS of the photos it covers. An empty bucket is 0. MAX, not average: a 2-minute bucket holding ONE
    /// heavily-viewed 44s photo should glow FULL red — the average washed that out (44s across 20 photos read
    /// like ~2s, near-black). The hottest member drives the bucket's heat, so attention is never hidden by
    /// dilution. The MAX SECONDS are fed into the pure-absolute curve above (not pre-curved intensities), so the
    /// zoomed display stays coherent with the granularity. DISPLAY-COLOUR only — the per-photo ViewTime accrual
    /// / split is unchanged.
    static func bucketMax(_ values: [Double]) -> Double {
        values.max() ?? 0
    }

    // MARK: Colour (single hot hue, black → hotColour)

    /// The black-to-hotColour ramp for a raw `value` (seconds) — the one call the Spine makes per mark. Pure
    /// absolute: `rgb = hotColour * lift(value)`. Black at 0 seconds (never viewed); a dark hot near the floor
    /// for a brief view; bright hot near a full dwell. `peak` is ignored (compat only — see `intensity`).
    static func color(value: Double, peak: Double = 0, gamma: Double = ViewTimeHeatmap.gamma) -> Color {
        let l = lift(value: value, gamma: gamma)
        return Color(red: hotColour.r * l, green: hotColour.g * l, blue: hotColour.b * l)
    }

    /// The ramp colour for an already-normalised `intensity` (0...1) — applies the gamma + floor lift then
    /// scales `hotColour`. Kept for the call sites that hold a normalised intensity directly; 0 stays pure
    /// black (no floor pedestal on an unviewed mark).
    static func color(intensity: Double, gamma: Double = ViewTimeHeatmap.gamma) -> Color {
        let i = min(1, max(0, intensity))
        guard i > 0 else { return Color(red: 0, green: 0, blue: 0) }
        let shaped = pow(i, gamma)
        let l = floor + (1 - floor) * shaped
        return Color(red: hotColour.r * l, green: hotColour.g * l, blue: hotColour.b * l)
    }

    /// The GLOW colour under a strongly-viewed mark — derived from `hotColour` (lightened toward white) so a
    /// hot mark glows in the SAME hue, not a separate constant. `nil` (`.clear`) below the threshold and on a
    /// never-viewed mark. The Spine applies it as a shadow; the opacity scales with the lift so a brighter mark
    /// glows more.
    static let glowThreshold: Double = 0.4
    static func glow(value: Double) -> Color {
        let l = lift(value: value)
        guard l > glowThreshold else { return .clear }
        // Lighten hotColour toward white for the glow (a soft halo, not the saturated mark colour).
        let lr = hotColour.r + (1 - hotColour.r) * 0.4
        let lg = hotColour.g + (1 - hotColour.g) * 0.4
        let lb = hotColour.b + (1 - hotColour.b) * 0.4
        return Color(red: lr, green: lg, blue: lb).opacity(l * 0.6)
    }
}
