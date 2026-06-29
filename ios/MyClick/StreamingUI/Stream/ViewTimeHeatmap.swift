import SwiftUI

// MARK: - ViewTimeHeatmap — the black-to-blue RELATIVE colour ramp + bucket averaging (ADR-0022 §2.2–§2.4, Slice D)
//
// The Timeline Spine's heatmap is a ViewTime ATTENTION map, not a binary seen/unseen strip. A single hue
// (blue) carries it: a NEVER-viewed photo is BLACK; the more you have viewed a photo, the brighter BLUE it
// glows against the dark Stream UI — attention literally lights up on the strip.
//
// RELATIVE scaling (§2.3): the scale is relative to the user's OWN stream. The single most-viewed photo maps
// to FULL blue; every other photo is scaled against it. There is NO absolute "5s = this shade" constant — the
// brightest mark on your strip is always your own most-looked-at photo, whatever the number happens to be.
//
// ZOOMED-OUT buckets (§2.4): when several photos collapse onto one timeline row, that row projects ONE mark =
// the AVERAGE ViewTime of the photos it covers (averaging, not summing or max, so a row of mostly-unseen
// photos with one heavily-viewed one reads dim, not bright — the relative scale stays honest as you zoom).
//
// PRIVACY: this is pure on-device projection of the on-device ViewTime field. It never reads or writes a
// server seam.
enum ViewTimeHeatmap {

    /// The relative normaliser: the intensity (0...1) of `value` against the stream's own `peak` (the single
    /// most-viewed photo's ViewTime, §2.3). A `value <= 0` (never viewed) is 0 (black). A non-positive `peak`
    /// (nobody has viewed anything yet) yields 0 for every photo — the whole strip is black, which is correct.
    static func intensity(value: Double, peak: Double) -> Double {
        guard peak > 0, value > 0 else { return 0 }
        return min(1, max(0, value / peak))
    }

    /// The bucket's projected ViewTime (§2.4) = the AVERAGE ViewTime of the photos it covers. An empty bucket
    /// is 0. Averaging (not summing / max) keeps the relative scale honest as you zoom out.
    static func bucketAverage(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    /// The black-to-blue ramp colour for a normalised `intensity` (0...1). Black at 0 (never viewed) → a
    /// bright blue at 1 (the stream's most-viewed photo). The brightness is the intensity; the hue stays
    /// blue throughout (a single hue, §2.2). `gamma` shapes the ramp so low ViewTimes still read above black
    /// without washing the top out — an ADR-0022 §7 on-device tunable (default 0.7 lifts the low end gently).
    ///
    /// The ramp interpolates from pure black to a saturated blue in RGB so a 0-intensity mark is genuinely
    /// black (recedes into the dark Stream UI) and a 1-intensity mark is the brightest blue on the strip.
    static func color(intensity: Double, gamma: Double = 0.7) -> Color {
        let i = min(1, max(0, intensity))
        guard i > 0 else { return Color(red: 0, green: 0, blue: 0) }
        let shaped = pow(i, gamma)
        // Black → blue: blue channel rises fastest, a little green lifts the top toward a luminous (not navy)
        // blue, red stays low so the hue never drifts toward white/cyan-grey. These stops are the §7 visual
        // tunable to be settled on-device against the real dark UI + photo set.
        let r = 0.05 * shaped
        let g = 0.35 * shaped
        let b = 0.30 + 0.70 * shaped
        return Color(red: r, green: g, blue: b)
    }

    /// Convenience: the ramp colour for a raw `value` against the stream `peak` — `color(intensity:)` of
    /// `intensity(value:peak:)`. The one call the Spine makes per mark.
    static func color(value: Double, peak: Double, gamma: Double = 0.7) -> Color {
        color(intensity: intensity(value: value, peak: peak), gamma: gamma)
    }
}
