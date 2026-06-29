import SwiftUI

// MARK: - ViewTimeHeatmap — black-to-blue ATTENTION ramp, ABSOLUTE saturating curve + faint relative tilt (single hue)
//
// The Timeline Spine's heatmap is a ViewTime ATTENTION map, not a binary seen/unseen strip. A single hue
// (blue) carries it: a NEVER-viewed photo is BLACK; the more SECONDS you have spent on a photo, the brighter
// BLUE it glows against the dark Stream UI — attention literally lights up on the strip.
//
// WHY THIS CHANGED (was pure RELATIVE `value/peak`):
//   The old mapping was purely relative to the stream's own peak, so the single most-viewed photo ALWAYS
//   maxed out regardless of how few seconds it had: a 2s glance looked as hot as a 20s dwell, and a lone
//   first-viewed photo gave one bright mark on black with no real meaning. Brightness must MEAN real attention.
//
// THE BLEND (mostly ABSOLUTE, with a faint relative edge for the leader):
//   1. Absolute saturating base — `absInt(s) = 1 - exp(-s / tau)`, with `s` = the photo's ViewTime seconds.
//      The human dial is `fullyHotSeconds` (default ~25): `tau = fullyHotSeconds / 2.303`, so a photo at
//      ~fullyHotSeconds reads ~0.9 (near-max). Brightness now tracks REAL SECONDS, not "the max of the set":
//      a 20s photo ALONE reads bright (~0.8); a 2s photo ALONE reads dim (~0.15).
//   2. Faint relative tilt at the top — `intensity(s) = absInt(s) * (1 - relTilt + relTilt * (s / peak))`,
//      with `relTilt` small (default 0.15). The top photo (s == peak) keeps its FULL absInt (the tilt never
//      dims the leader); every other photo is nudged slightly dimmer so the single most-viewed still edges
//      ahead. Result clamped to 0...1.
//
// COLOUR: a single blue hue (black → luminous blue). The seconds→intensity step above now carries the
//   non-linearity, so the colour ramp is retuned toward ~linear (`gamma` default 0.85, a mild lift) to avoid
//   double-compressing. The brightness range is widened a touch for pop — but NO new hues.
//
// ZOOMED-OUT buckets: a bucket's mark is the curve applied to the AVERAGE SECONDS of its member photos
//   (`StreamViewModel.spineMarks` averages seconds via `ViewTimeHeatmap.bucketAverage`, THEN feeds those
//   average seconds here as `value` against the bucket peak) — so the display stays coherent with the
//   granularity. A bucket of [20s, 0s, 0s, 0s] reads like ~5s, not like 20s.
//
// PRIVACY: this is a DISPLAY mapping only — a pure on-device projection of the on-device ViewTime field. It
//   never reads or writes a server seam; the stored `viewTime`, flush, sync posture, and EXIF/XMP are
//   UNCHANGED (no migration, no PROTOCOL change).
enum ViewTimeHeatmap {

    // MARK: Tunables (ADR-0022 §7 on-device dials — trivially tweakable for live tuning)

    /// The seconds at which a photo reads NEAR-MAX brightness on its own (absolute anchor). `tau` is derived so
    /// `absInt(fullyHotSeconds) ≈ 0.9`. Carl tunes THIS live on the glass to taste.
    static let fullyHotSeconds: Double = 25
    /// How much the faint relative tilt nudges non-leaders dimmer (0 = pure absolute; 1 = strongly relative).
    /// Small so the curve stays mostly absolute — the leader keeps its full absolute value, others edge down.
    static let relTilt: Double = 0.15
    /// The colour-ramp shaping exponent. The seconds→intensity curve already carries the non-linearity, so this
    /// stays near linear (a mild 0.85 lifts the low end gently) to avoid double-compressing the brightness.
    static let gamma: Double = 0.85
    /// The black→blue RGB stops (a single luminous blue hue; widened a touch for pop, no new hues). Each channel
    /// is `base + range * shaped`. Blue dominates; a little green lifts the top toward luminous (not navy) blue;
    /// red stays low so the hue never drifts toward white/cyan-grey.
    static let redBase: Double = 0,    redRange: Double = 0.06
    static let greenBase: Double = 0,  greenRange: Double = 0.40
    static let blueBase: Double = 0.28, blueRange: Double = 0.72

    /// `tau` for the absolute saturating curve, derived from `fullyHotSeconds` so ~fullyHotSeconds reads ~0.9.
    /// (2.303 ≈ ln(10); `1 - exp(-fullyHotSeconds/tau) = 1 - exp(-2.303) ≈ 0.9`.)
    private static var tau: Double { fullyHotSeconds / 2.303 }
    private static let eps = 1e-9

    // MARK: Intensity (the BLENDED absolute + faint-relative curve, 0...1)

    /// The mark's brightness intensity (0...1) for a photo at `value` seconds, against the stream/bucket `peak`
    /// (the single most-viewed mark's seconds, §2.3). The curve is the absolute saturating base nudged by a
    /// faint relative tilt so the leader edges ahead. A `value <= 0` (never viewed) is 0 (black). A non-positive
    /// `peak` collapses the tilt to neutral (no relative information) — the absolute base still carries it.
    static func intensity(value: Double, peak: Double) -> Double {
        guard value > 0 else { return 0 }
        // 1) Absolute saturating base: brightness from REAL seconds, independent of the rest of the set.
        let absInt = 1 - exp(-value / tau)
        // 2) Faint relative tilt: the leader (value == peak) keeps full absInt; others nudge slightly dimmer.
        //    With a non-positive peak there is no relative info, so the ratio falls back to 1 (neutral tilt).
        let ratio = peak > 0 ? min(1, value / peak) : 1
        let tilt = (1 - relTilt) + relTilt * ratio
        return min(1, max(0, absInt * tilt))
    }

    /// The bucket's projected ViewTime (§2.4) = the AVERAGE SECONDS of the photos it covers. An empty bucket is
    /// 0. Averaging (not summing / max) keeps the curve honest as you zoom: a row of mostly-unseen photos with
    /// one heavily-viewed one reads dim. The AVERAGE SECONDS are fed into the curve above (not pre-curved
    /// intensities), so the zoomed display stays coherent with the granularity.
    static func bucketAverage(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    // MARK: Colour (single blue hue)

    /// The black-to-blue ramp colour for a normalised `intensity` (0...1). Black at 0 (never viewed) → a bright
    /// luminous blue at 1. The brightness is the intensity; the hue stays blue throughout (a single hue, §2.2).
    /// `gamma` shapes the ramp; it stays near linear because the seconds→intensity step already carries the
    /// non-linearity (default 0.85, a mild lift). RGB stops are the §7 visual tunables above.
    static func color(intensity: Double, gamma: Double = ViewTimeHeatmap.gamma) -> Color {
        let i = min(1, max(0, intensity))
        guard i > 0 else { return Color(red: 0, green: 0, blue: 0) }
        let shaped = pow(i, gamma)
        let r = redBase + redRange * shaped
        let g = greenBase + greenRange * shaped
        let b = blueBase + blueRange * shaped
        return Color(red: r, green: g, blue: b)
    }

    /// Convenience: the ramp colour for a raw `value` (seconds) against the stream/bucket `peak` —
    /// `color(intensity:)` of `intensity(value:peak:)`. The one call the Spine makes per mark.
    static func color(value: Double, peak: Double, gamma: Double = ViewTimeHeatmap.gamma) -> Color {
        color(intensity: intensity(value: value, peak: peak), gamma: gamma)
    }
}
