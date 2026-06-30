import SwiftUI

// MARK: - StreamHeart — the per-photo heart's PURE logic + its dark-red ViewTime-fill colour (Heart Slice A)
//
// All the heart's decisions are pure functions of two inputs — the explicit favourite tri-state (`nil`/`true`/
// `false`) and the photo's accrued ViewTime seconds — so they are trivially unit-testable away from SwiftUI:
//
//   - `fillFraction(viewTimeSeconds:)` — the bottom-to-top dark-red gauge fraction (0...1), a linear
//      progress-to-kept clipped to the heart shape. Brims (1.0) at the unified keep threshold.
//   - `effectiveHearted(favourite:viewTimeSeconds:)` — the effective hearted state: a manual choice WINS; absent
//      an explicit choice, an auto-full (ViewTime >= the keep threshold) counts; an explicit `false` overrides an
//      auto-full.
//
// PRIVACY: a pure on-device display projection over the on-device favourite + ViewTime fields. No server seam,
// no receipts, never written into a developed photo's EXIF/XMP. No migration, no PROTOCOL change.
enum StreamHeart {

    /// The dark-red the heart FILLS with as ViewTime accrues (~#8B0000 — a darkened red, the named tunable). A
    /// deeper red than the heatmap's bright `hotColour` so the brimming heart reads as a deliberate "kept" mark,
    /// not the same hue as the Spine's attention glow.
    static let fillColour = Color(red: 0x8B / 255, green: 0x00 / 255, blue: 0x00 / 255)

    /// The bottom-to-top fill fraction (0...1) of the heart's dark-red ViewTime gauge for `viewTimeSeconds`:
    /// `clamp(viewTimeSeconds / keepThresholdSeconds, 0, 1)` — a LINEAR progress-to-kept, brimming at the unified
    /// keep threshold (`StreamSettings.keepThresholdSeconds`, the SAME number the heatmap saturates at, so
    /// fully-hot == heart-full == keep threshold). 0 for a never-viewed photo; 1 once it reaches the threshold.
    static func fillFraction(viewTimeSeconds: Double) -> Double {
        let threshold = StreamSettings.keepThresholdSeconds
        guard threshold > 0 else { return viewTimeSeconds > 0 ? 1 : 0 }
        return min(1, max(0, viewTimeSeconds / threshold))
    }

    /// The EFFECTIVE hearted state: `favourite ?? (viewTimeSeconds >= keepThresholdSeconds)`.
    ///   - An explicit `favourite` (manual heart / un-heart) ALWAYS wins.
    ///   - Absent an explicit choice (`nil`), an AUTO-FULL (ViewTime at/over the keep threshold) counts as hearted.
    ///   - So an explicit `false` overrides an auto-full (the user un-hearted a photo they dwelled on), and an
    ///     explicit `true` hearts a photo they barely looked at.
    static func effectiveHearted(favourite: Bool?, viewTimeSeconds: Double) -> Bool {
        favourite ?? (viewTimeSeconds >= StreamSettings.keepThresholdSeconds)
    }

    /// PURE: should the one-shot 100% PUMP fire on this `filled` change? The celebratory pulse (a springy scale
    /// + a light haptic) is a COMPLETION signal, so it fires ONCE on the transition INTO full and never while it
    /// stays full or when it drops back out — exactly a rising edge `false → true`. The view feeds it the old +
    /// new `filled` (effective-hearted) value; whether full was reached by dwell crossing the keep threshold or
    /// by a manual tap is irrelevant here (both flip `filled` to true). Factored out so the once-only rule is
    /// unit-tested without a SwiftUI host.
    static func shouldPump(wasFilled: Bool, isFilled: Bool) -> Bool {
        isFilled && !wasFilled
    }
}
