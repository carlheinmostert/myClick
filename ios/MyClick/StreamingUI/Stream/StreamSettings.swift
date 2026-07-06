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
    static let keepThresholdSeconds: Double = 15
}
