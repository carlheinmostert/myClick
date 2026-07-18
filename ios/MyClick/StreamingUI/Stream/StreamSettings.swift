import Foundation

// MARK: - StreamSettings — the Stream's shared on-device tunables (single source of truth)
//
// One small home for the Stream's cross-feature numeric dials, so two features that MUST agree on a number read
// the SAME constant rather than each carrying its own copy that can drift.
//
// Heart Slice A unifies the heatmap's saturation point with the heart's keep threshold: "fully hot" (the Spine
// heatmap reads near-max brightness) == "heart full" (a photo's per-photo heart brims) == the keep threshold.
// `ViewTimeHeatmap.fullyHotSeconds` now reads `keepThresholdSeconds`, and `StreamHeart.fillFraction` divides by
// the SAME number — so tuning this ONE dial moves both the heatmap saturation point AND the heart-full point
// together. (Was 29 in the heatmap, then 30 here; halved to 15 — K35 — one number now, trivially tweakable.)
//
// PRIVACY: a pure on-device display dial. It never reads or writes a server seam, never enters a developed
// photo's EXIF/XMP, and is not a protocol value (no migration, no PROTOCOL change).
enum StreamSettings {

    /// The seconds of accrued ViewTime at which a photo is considered KEPT — the unified threshold for BOTH the
    /// heatmap saturation point (`ViewTimeHeatmap.fullyHotSeconds`) AND the per-photo heart's full-fill point
    /// (`StreamHeart.fillFraction` / `effectiveHearted`). A photo whose ViewTime reaches this brims its heart
    /// and auto-counts as hearted (absent an explicit choice). The headline human dial.
    static let keepThresholdSeconds: Double = 10

    /// GRID-ATTENTION BOOST. In a multi-column grid a photo earns strictly its pixel-fraction of each second.
    /// Grid cells are SQUARE, which is what makes that fraction so small: at 2-across a tile is half the
    /// viewport WIDTH and — being square — half the width TALL, so on a ~19.5:9 phone it covers
    /// (w/2)^2 / (w * 2.17w) ~= 1/9 of the viewport, not the ~1/2 the column count suggests. Unboosted, a
    /// 2-across tile would therefore take ~9x longer than a full-screen dwell to reach the keep threshold
    /// (~90s vs ~10s).
    ///
    /// Browsing a grid IS attention to several photos at once, so each on-screen cell's raw area share is
    /// multiplied by this (clamped to 1.0 — a full-screen cell still earns at most 1.0/s) before accrual. The
    /// single dial for grid accrual speed: at 3x, 2-across earns ~1/3 of a second per second and so brims a
    /// heart in ~30s. MEASURED ON DEVICE at ~30s (Carl, build 1907), which is the reading this arithmetic is
    /// reconciled against — an earlier version of this comment said ~1/6, ~6x and ~20s, and all three were
    /// wrong (they came from treating the tile as a width fraction rather than an area).
    ///
    /// Applied ONLY on the live-grid path (`refreshOnScreenAreaSharesFromLiveGrid`), never the 1-up/peek path
    /// (already 1.0).
    static let gridAttentionBoost: Double = 3
}
