import CoreGraphics

/// A wider, in-memory-only review snapshot for one filled slot: the captured frame cropped to a
/// GENEROUS context box around the face (so Carl can actually judge the shot), plus the rectangle —
/// in this snapshot's own pixel space — where the matcher crop sits. The view overlays that rect as a
/// dashed marker. Carries the stored capture score so the review badge reuses the exact value computed
/// at capture. No frame ever leaves memory or hits disk (ADR-0004 / protocol Flow A).
struct SlotReview {
    /// The wider context crop (face box expanded ~0.9 on each side, clamped to frame). In-memory only.
    let image: CGImage
    /// The matcher-crop extent, in `image`'s pixel coordinates (top-left origin). A faithful
    /// approximation of the aligned-crop region: the square-margin box `FaceAlignment` uses as its
    /// fallback (`rect` expanded by `FaceAlignment.marginFraction`, squared, clamped). Landmark
    /// alignment may rotate/scale the actual crop slightly, so this is an approximation, not exact.
    let matcherRect: CGRect
    /// The headline composite score (0...1) stored on the slot's `QualityCapture`. Display-only.
    let score: Double
}

/// DEV-ONLY transient instrumentation for one committed best-of-window: the SEED score (the first
/// qualifying frame that opened the window) versus the BEST score (the winner that was actually committed).
/// Lets us measure how often the half-second window actually picks a better frame than the first one, and
/// by how much. This is in-memory display state ONLY — it is never persisted, never enters `QualityCapture`
/// or the encrypted roster, and is zeroed on the exact same exit paths as the review snapshots.
struct WindowStat {
    /// The composite score (0...1) of the FIRST qualifying frame, captured once when the window opened.
    let seed: Double
    /// The composite score (0...1) of the winner that was committed (== the window's running best).
    let best: Double
    /// How many times the running best was strictly improved over the seed during the window. Zero means the
    /// seed frame stayed the winner. Display-only.
    let improvementCount: Int
    /// Did the window pick a strictly better frame than the one that opened it?
    var improved: Bool { best > seed }
    /// How much better the committed winner is than the seed, on the 0...1 composite scale. >= 0.
    var uplift: Double { best - seed }
}

/// One PER-LOOK set-cohesion readout (#282, Signal A): the look's display name (`"base"` for the no-glasses
/// set, else the variant name), how many captures it holds, and that look's `SetQuality.cohesion` — the mean
/// pairwise cosine over its captures, or nil for a look with fewer than two captures (no pair to measure; the
/// UI shows "n/a"). A diagnostic instrument only — nothing here gates, thresholds, or steers capture; the
/// on-screen readout is dev-gated (MYCLICK_DEVELOPER + the capture-quality toggle), the value carries no pixels.
struct SetCohesionReadout: Identifiable {
    var id: String { name }
    let name: String
    let count: Int
    /// Mean pairwise cosine over this look's captures; nil for <2 captures.
    let cohesion: Double?

    /// A cohesion value rendered to three decimals, or "n/a" when nil (a look with fewer than two captures).
    /// Shared formatting so the dev log line and the on-screen readout print the identical number.
    static func fmt(_ value: Double?) -> String {
        guard let value else { return "n/a" }
        return String(format: "%.3f", value)
    }

    /// One readout as a plain "<name> 0.612" / "<name> n/a" line for the on-screen list.
    var line: String { "\(name) \(Self.fmt(cohesion))" }
}
