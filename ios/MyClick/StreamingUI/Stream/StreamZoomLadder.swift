import Foundation
import CoreGraphics

// MARK: - StreamZoomLadder — the CONTINUOUS zoom scale + the friendly-unit bucket ladder (Item 6)
//
// The Stream's zoom is no longer four discrete steps (feed / 5-min / 30-min / day). It is a CONTINUOUS scale
// driven by the pinch gesture, off which we auto-select the visible bucket GRANULARITY from one single
// source-of-truth ladder of friendly time units. Pinch out → a coarser rung (bigger buckets, fewer blocks);
// pinch in → a finer rung, with Feed (per-photo) as the floor.
//
// DESIGN (all the tunables live HERE, §7-style):
//   - `BucketLadder.rungs` is the ONE array of bucket spans in seconds, finest → coarsest, with `0` = Feed
//     (no bucketing, the per-photo level). Editing this array is the only place the ladder changes.
//   - The continuous `scale` is a unit-ish magnitude (1.0 = the Feed floor) that GROWS as you pinch OUT. We
//     map it through a log to a continuous "rung position" (a Double index into `rungs`), so each doubling of
//     the scale advances a comfortable, even amount along the ladder — the pinch feels smooth, not jumpy.
//   - The VISIBLE rung is that continuous position ROUNDED to the nearest whole rung; the feed + spine render
//     at that rung's bucket span, while the underlying scale stays continuous (so a small extra pinch doesn't
//     immediately jump a rung — there is hysteresis built into the round()).
//
// PRIVACY: pure geometry/time math. No store, no clock, no server seam.

/// The single source-of-truth bucket ladder (Item 6 — the friendly-unit ladder). Finest → coarsest; index 0
/// is the Feed floor (per-photo, no bucketing). Every other rung is a friendly time span in seconds. This is
/// the ONLY place the ladder is defined; the continuous scale snaps onto these rungs.
enum BucketLadder {

    /// The ladder of bucket spans in SECONDS, finest → coarsest. `0` ⇒ Feed (per-photo). The rest are the
    /// friendly units from the brief: 1m, 2m, 5m, 10m, 15m, 30m, 1h, 2h, 6h, 12h, 1d, 1wk. Tunable — add or
    /// remove a rung here and the whole zoom ladder follows.
    static let rungs: [TimeInterval] = [
        0,                  // 0  — Feed (per-photo, the floor)
        60,                 // 1  — 1m
        120,                // 2  — 2m
        300,                // 3  — 5m
        600,                // 4  — 10m
        900,                // 5  — 15m
        1800,               // 6  — 30m
        3600,               // 7  — 1h
        7200,               // 8  — 2h
        21600,              // 9  — 6h
        43200,              // 10 — 12h
        86400,              // 11 — 1d
        604800              // 12 — 1wk
    ]

    /// The number of selectable rungs (incl. Feed).
    static var count: Int { rungs.count }

    /// The friendly label for a rung INDEX (0 = "Feed"). Out-of-range indices clamp to the ends. The label is
    /// the bucket-header unit shown on each block and the pill's zoom readout.
    static func label(forRung rung: Int) -> String {
        let i = max(0, min(rungs.count - 1, rung))
        return label(forSeconds: rungs[i])
    }

    /// The friendly label for a bucket span in SECONDS. `0` ⇒ "Feed". Sub-hour spans read in minutes, sub-day
    /// in hours, then days, then weeks — the same units the ladder is built from.
    static func label(forSeconds secs: TimeInterval) -> String {
        guard secs > 0 else { return "Feed" }
        if secs < 3600 { return "\(Int((secs / 60).rounded()))m" }
        if secs < 86400 { return "\(Int((secs / 3600).rounded()))h" }
        if secs < 604800 { return "\(Int((secs / 86400).rounded()))d" }
        let weeks = Int((secs / 604800).rounded())
        return weeks == 1 ? "1wk" : "\(weeks)wk"
    }

    /// The bucket span in SECONDS for a rung INDEX (clamped). `0` (Feed) ⇒ 0.
    ///
    /// VESTIGIAL (continuous zoom + gap clustering, 2026-06-30): grouping is now GAP-BASED and DECOUPLED from
    /// zoom, so this span no longer drives any clustering — `rungPosition` is purely the continuous SIZE axis.
    /// Retained only as the size-axis's even-spacing backbone (one rung per scale-doubling) and for the
    /// persisted-coarse-level bridge; nothing reads it as a time window anymore.
    static func seconds(forRung rung: Int) -> TimeInterval {
        rungs[max(0, min(rungs.count - 1, rung))]
    }

    /// The HONEST SIZE label for a zoom rung (continuous zoom, 2026-06-30). Since the rung is now purely a SIZE
    /// step (not a time bucket), the old duration labels ("10m", "30m", "1d") are misleading — they imply a fixed
    /// clock window that no longer exists. This labels the SIZE axis truthfully: "Feed" (the actual photos, 1-up)
    /// at the floor, then "Big" → … → "Tiny" as the photos shrink and more fit across. The pill's jump-to-size
    /// segments + any size readout use THIS; the gap-cluster headers carry the real per-cluster span separately.
    static func sizeLabel(forRung rung: Int) -> String {
        let i = max(0, min(rungs.count - 1, rung))
        if i == 0 { return "Feed" }
        // Spread a small, legible set of size words evenly across the non-Feed rungs (finest → coarsest).
        let words = ["Big", "Large", "Medium", "Small", "Tiny"]
        let nonFeed = max(1, rungs.count - 1)          // rungs 1...count-1
        let pos = i - 1                                  // 0-based across the non-Feed rungs
        let bucket = min(words.count - 1, pos * words.count / nonFeed)
        return words[bucket]
    }
}

/// The pure continuous-scale ⇄ ladder-rung mapping (Item 6). Factored out of the view + model so the
/// scale→rung selection, the clamping, and the pinch-step are unit-testable with no SwiftUI, no gesture, and
/// no clock.
enum StreamZoomScale {

    /// The Feed floor of the continuous scale. `scale == 1.0` is fully zoomed in (Feed, per-photo); the scale
    /// only ever grows from here as you pinch out. It can never go below this floor (Feed is the floor, Item 6).
    static let minScale: CGFloat = 1.0

    /// The ceiling of the continuous scale — the scale at which the COARSEST ladder rung is selected. Past
    /// this a further pinch-out does nothing (you are already at the widest bucket). Derived so the whole
    /// ladder is reachable across `[minScale, maxScale]` (see `rungPosition`).
    static let maxScale: CGFloat = 4096.0   // 2^12 — one doubling per rung across the 13-rung ladder

    /// How many scale-doublings advance ONE rung along the ladder (the §7 pinch-sensitivity tunable). The
    /// ladder has `BucketLadder.count - 1` gaps; across `[minScale, maxScale]` (12 doublings for the default
    /// 4096 ceiling) that is exactly one doubling per rung, so a 2× pinch advances ~one friendly unit — a
    /// smooth, predictable feel.
    static var doublingsPerRung: CGFloat {
        let gaps = CGFloat(max(1, BucketLadder.count - 1))
        return log2(maxScale / minScale) / gaps
    }

    /// Clamp a raw continuous scale into the valid `[minScale, maxScale]` window.
    static func clampScale(_ scale: CGFloat) -> CGFloat {
        max(minScale, min(maxScale, scale))
    }

    /// The CONTINUOUS rung position (a Double index into `BucketLadder.rungs`) for a continuous `scale`. At
    /// `minScale` this is 0.0 (Feed); it rises smoothly with `log2(scale)`. NOT rounded — this is the smooth
    /// underlying position; `visibleRung` rounds it to the rendered granularity. Clamped to `[0, count-1]`.
    static func rungPosition(forScale scale: CGFloat) -> CGFloat {
        let s = clampScale(scale)
        let pos = log2(s / minScale) / doublingsPerRung
        return max(0, min(CGFloat(BucketLadder.count - 1), pos))
    }

    /// The VISIBLE rung INDEX for a continuous `scale` — the continuous position rounded to the nearest whole
    /// rung. This is the granularity the feed + spine actually render at; the `.rounded()` gives natural
    /// hysteresis so a tiny extra pinch past a midpoint flips the rung but a jitter around a rung does not.
    static func visibleRung(forScale scale: CGFloat) -> Int {
        let pos = rungPosition(forScale: scale)
        return max(0, min(BucketLadder.count - 1, Int(pos.rounded())))
    }

    /// The continuous `scale` that lands EXACTLY on a rung INDEX — the inverse of `rungPosition`. Used to seed
    /// the continuous scale from a restored discrete rung (so a relaunch resumes at the saved granularity) and
    /// to map a pill segment tap onto the continuous scale.
    static func scale(forRung rung: Int) -> CGFloat {
        let r = CGFloat(max(0, min(BucketLadder.count - 1, rung)))
        return clampScale(minScale * pow(2, r * doublingsPerRung))
    }

    /// Apply a live pinch magnification `factor` (the `MagnificationGesture` value: 1.0 = no change, >1 zoom
    /// IN per Apple's convention, <1 zoom OUT) to a base `scale`, returning the new clamped continuous scale.
    ///
    /// CONVENTION (Item 6): the Stream's `scale` grows as you ZOOM OUT (coarser). The system pinch `factor`
    /// is >1 when fingers SPREAD (zoom in). So a spread (factor > 1) should LOWER our scale (toward Feed) and a
    /// pinch (factor < 1) should RAISE it (coarser) — i.e. we divide by the factor. Continuous + clamped, so
    /// the gesture drives the scale smoothly the whole time, not just at discrete thresholds.
    static func applyPinch(base: CGFloat, factor: CGFloat) -> CGFloat {
        guard factor > 0 else { return clampScale(base) }
        return clampScale(base / tunedPinchFactor(factor))
    }

    /// The continuous `scale` that lands on an arbitrary rung POSITION, not just an integer rung. Used by the
    /// cumulative gesture path so a live pinch can be anchored to the scale at finger-down and then mapped directly
    /// from the recognizer's cumulative magnification. That makes zoom position independent of gesture-frame
    /// cadence: a dropped frame no longer turns into an under-responsive, capped incremental tick.
    static func scale(forRungPosition position: CGFloat) -> CGFloat {
        let p = max(0, min(CGFloat(BucketLadder.count - 1), position))
        return clampScale(minScale * pow(2, p * doublingsPerRung))
    }

    /// Apply a CUMULATIVE gesture magnification to the scale captured at finger-down. Unlike `applyPinch`, this is
    /// not a per-tick delta and therefore is not soft-capped per delivered frame. The same physical finger distance
    /// lands at the same zoom position even if the device is hot and SwiftUI delivers fewer gesture updates.
    static func applyCumulativePinch(base: CGFloat, magnification: CGFloat) -> CGFloat {
        guard magnification > 0 else { return clampScale(base) }
        return clampScale(base / tunedCumulativePinchFactor(magnification))
    }

    /// Device-feel curve for the incremental (per-tick) pinch factor — the curve the LIVE grid pinch actually runs
    /// through (`applyPinch`, driven every gesture tick by `StreamGridView`'s recognizer via the Coordinator's
    /// `applyZoom`). Work in log space so spread/pinch are symmetric, apply the ONE feel gain (`cumulativeGain`),
    /// and soft-cap a single fast tick so a dropped-frame catch-up can't overshoot.
    ///
    /// RESPONSIVENESS + LIVE SLIDER (2026-07-14): the gain is now `cumulativeGain` (default 4.0) rather than the
    /// old hard-wired ~1.0 taper, so the live grid pinch responds proportionally more per unit of finger travel (it
    /// was under-responsive) AND the Developer > Feel "Stream zoom gain" slider — which writes `cumulativeGain` —
    /// actually moves the live feel. Previously that slider only touched the (unused) cumulative path while the
    /// live grid ran this function's fixed gain: a silent disconnect. The soft cap scales WITH the gain
    /// (`0.16 * gain`, = 0.64 at the 4.0 default) so a snappier slider setting raises the per-tick ceiling
    /// proportionally while a runaway tick is still tanh-damped.
    static func tunedPinchFactor(_ factor: CGFloat) -> CGFloat {
        guard factor > 0 else { return 1 }
        let raw = log2(factor)
        guard raw != 0 else { return 1 }
        let sign: CGFloat = raw >= 0 ? 1 : -1
        let magnitude = abs(raw)
        let boosted = magnitude * cumulativeGain
        // Soft-cap the per-tick step, scaled by the gain so a snappier slider setting RAISES the cap rather than
        // clipping the extra responsiveness away. (This read "0.32 at the 2.0 default (unchanged)" — the default
        // moved to 4.0 on 2026-07-15, which makes the cap 0.64. The cap tracks `cumulativeGain`; don't restate it.)
        let maxDoublingsPerTick: CGFloat = 0.16 * cumulativeGain
        let curved = maxDoublingsPerTick * CGFloat(tanh(Double(boosted / maxDoublingsPerTick)))
        return pow(2, sign * curved)
    }

    /// THE ONE ZOOM-FEEL GAIN (#606) — how many scale-doublings (= ladder rungs, at one doubling per rung) a
    /// finger-distance doubling advances. With the log-linear size ramp this is the ONE feel dial left: higher =
    /// snappier (fewer mm per column stop), lower = calmer (wider stops). It now drives BOTH pinch paths off the
    /// SAME dial: the LIVE grid pinch (the incremental `tunedPinchFactor` → `applyPinch` the Coordinator runs every
    /// tick) and the cumulative `tunedCumulativePinchFactor`. Default 4.0 — Carl's on-glass pick (2026-07-15,
    /// tuned live from the earlier 2.0, which was still under-responsive). Live-tunable from
    /// Settings > Developer > Feel (the "Stream zoom gain" slider writes straight through
    /// `AppSettings.streamZoomGain`, which sets this on every change), so the slider now moves the ACTUAL live
    /// feel with no rebuild AND tunes from this default.
    ///
    /// MUTABLE SHARED STATE — this line used to claim "unit tests pin their own gain explicitly so a device-tuned
    /// value can never skew them". That was never true, and it is a trap: this is a `static var`, the suite runs in
    /// ONE process (`-parallel-testing-enabled NO`), so whatever a test leaves here bleeds into every test after it.
    /// Only `StreamZoomLadderTests` pins the gain at all, and its setUp/tearDown restore a hard-coded 2.0 — the
    /// PRE-2026-07-15 default, not this one — so it does not restore this value either. Every other test that drives
    /// a pinch path just reads whatever is ambient. A test that depends on the feel must pin the gain itself; one
    /// that does not should be written so the gain cannot change its outcome.
    /// DERIVED, not restated: this seed used to be a second literal `4.0` alongside
    /// `AppSettings.defaultStreamZoomGain`, i.e. a second home for one number — the same drift that had the
    /// gain's reset button announcing 2.0 while resetting to 4.0 (AF73). `AppSettings.init` overwrites this at
    /// launch anyway, so the seed only matters before that (and to tests that never build an `AppSettings`) —
    /// which is exactly when a silently-diverged copy would be hardest to spot.
    static var cumulativeGain: CGFloat = CGFloat(AppSettings.defaultStreamZoomGain)

    /// Cumulative grid-pinch feel curve. Work in log space so spread and pinch are symmetric; the gain maps
    /// finger-distance ratio to scale ratio with no per-frame cap (the cap made hot-device dropped frames feel
    /// sticky and then jumpy).
    static func tunedCumulativePinchFactor(_ magnification: CGFloat) -> CGFloat {
        guard magnification > 0 else { return 1 }
        let raw = log2(magnification)
        guard raw != 0 else { return 1 }
        return pow(2, raw * cumulativeGain)
    }
}
