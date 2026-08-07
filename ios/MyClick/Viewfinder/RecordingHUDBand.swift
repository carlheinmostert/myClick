// MyClick/Viewfinder/RecordingHUDBand.swift
//
// A38 — WHERE THE RECORDING HUD SITS, AND HOW MUCH GLASS THE FLOATING TOOLBAR MUST THEREFORE LEAVE ALONE.
//
// THE DEFECT THIS EXISTS TO FIX. The recording countdown is pinned top-centre at a FIXED offset
// (`max(topSafeInset, 12) + 8`). The floating toolbar's rest is a FRACTION of its safe frame
// (`PillRest.defaultRest` = 9% down), and that safe frame's only inset was the top safe area. In LANDSCAPE
// the Dynamic Island is on the SIDE — the top safe inset is 0, the inset collapses to nothing, and 9% of the
// full height puts the bar's centre inside the HUD's band. The toolbar is also painted AFTER the HUD and is
// not gated on recording, so it parks on top of the countdown for the whole clip and the photographer cannot
// see how long they have been rolling. That is what `reservedTopInset` fixes.
//
// PORTRAIT IS ALSO BROKEN, AND THIS FILE DELIBERATELY DOES NOT FIX IT. Measured live on an iPhone 17 Pro
// simulator (402 x 874 pt, build 2361) with a clip rolling in portrait:
//
//     viewfinder.recording.timer   y 129.00, h 32.33   ->  129.00 .. 161.33
//     floating toolbar (46pt)      y 109.33, h 46.00   ->  109.33 .. 155.33     OVERLAP 26.33pt
//
// The countdown sits BEHIND the toolbar there too — only the bottom edge of its capsule shows. The scope of
// this change was set to landscape-only on the understanding that portrait already cleared. It does not.
// Portrait is left alone rather than quietly widened, because moving the toolbar in portrait changes where
// it rests for every photographer on every clip, and that is a call to be made rather than assumed. DO NOT
// remove the landscape gate without that call.
//
// WHY PORTRAIT MISSES BY SO MUCH — it is not the same 9%-of-the-frame arithmetic. The HUD's `.overlay` hangs
// on a view that RESPECTS the safe area, so its top edge already starts at the layout safe inset, and the
// `.padding(.top,)` then adds `max(deviceSafeArea.top, 12) + 8` ON TOP of that. In portrait the HUD is
// therefore inset by the Island TWICE (129 = 62 + 67), which drives it down into the toolbar. In landscape
// both insets are 0, the two agree, and the numbers here are exact.
//
// SO: `band` below is measured FROM THE TOP OF THE GLASS, and equals the HUD's true position only where the
// layout's top safe inset is zero. That is landscape — the only case `reservedTopInset` gates on. Anywhere
// else it UNDER-reports, so it must not be reused as a general "where is the HUD" answer.
//
// WHY A SEPARATE, PURE TYPE. The bug is arithmetic, and arithmetic is exactly what a unit test can hold
// still — a screenshot can only show that today's numbers happen to work. Following `PillFloat` /
// `CaptureModeRouting` / `AppAudioSessionPlan`: host-free, no view, no geometry proxy, so the whole
// decision is pinned by `RecordingHUDBandTests` on any machine. It is also the SINGLE source of the HUD's
// offset — `ViewfinderView` reads `topPadding` for the HUD's own `.padding(.top,)` and `reservedTopInset`
// for the toolbar's safe frame, so the two can no longer drift apart, which is how they drifted apart here.

import CoreGraphics

enum RecordingHUDBand {

    /// The floor under the top safe inset, so the HUD still clears the status bar on a device (or an
    /// orientation) with no Island. Mirrors the `max(deviceSafeArea.top, 12)` the overlay used inline.
    static let topPaddingFloor: CGFloat = 12

    /// The breathing room between the safe inset (or the floor) and the HUD's first pixel.
    static let topPaddingGap: CGFloat = 8

    /// HOW TALL THE COUNTDOWN CAPSULE DRAWS. A body-sized monospaced line inside 6pt of vertical padding top
    /// and bottom. Measured live at 32.33pt on an iPhone 17 Pro at the default text size; 34 is that with a
    /// little headroom, so the reserve is generous rather than tight.
    ///
    /// This deliberately measures the CAPSULE ONLY. The held-rotation notice below it ("Rotation is held
    /// while recording") is NOT counted: it is transient, it appears only if the photographer turns the
    /// phone mid-clip, and reserving a permanent strip for a line that is usually absent would push the
    /// toolbar down the glass for every clip to clear something that is not there. If those two ever meet,
    /// the transient notice is the thing that should move, not the toolbar's resting place.
    ///
    /// A CONSTANT, NOT A MEASUREMENT. Reserving space needs an answer BEFORE the HUD lays out, and a
    /// measured height would feed a layout loop (toolbar frame depends on HUD height depends on the frame
    /// the HUD is laid out in). At very large Dynamic Type the real capsule grows past this and the toolbar
    /// would sit slightly high — visibly close, not overlapping, because the reserve still moves the bar
    /// most of the way clear. That is the honest trade and it is stated here rather than discovered.
    static let capsuleHeight: CGFloat = 34

    /// Where the HUD's FIRST PIXEL sits, measured from the top of the full glass, for a device-true top
    /// safe inset. The HUD's own `.padding(.top,)` reads exactly this.
    static func topPadding(topSafeInset: CGFloat) -> CGFloat {
        max(topSafeInset, topPaddingFloor) + topPaddingGap
    }

    /// The strip of glass the HUD owns while it is drawn, measured FROM THE TOP OF THE GLASS: down to the
    /// bottom of the countdown capsule.
    ///
    /// TRUE ONLY WHERE THE LAYOUT'S TOP SAFE INSET IS ZERO — i.e. landscape, the only case
    /// `reservedTopInset` acts on. In portrait the HUD's overlay already starts at the layout safe inset and
    /// this pad is added on top of it, so the real band sits ~62pt lower than this returns (see the file
    /// header's measurements). Do not reuse this as a general answer to "where is the HUD".
    static func band(topSafeInset: CGFloat) -> CGFloat {
        topPadding(topSafeInset: topSafeInset) + capsuleHeight
    }

    /// THE TOP INSET THE FLOATING TOOLBAR'S SAFE FRAME MUST CARRY.
    ///
    /// Normally that is just the device-true top safe inset — unchanged, so nothing about the toolbar's
    /// resting place moves in the overwhelmingly common case. While a VIDEO clip is rolling IN LANDSCAPE it
    /// is instead the HUD's whole band, so `PillFloat.resolveFrame` / `clampCentre` push the bar below the
    /// countdown by themselves — for the default anchor and for a dragged one alike, since the clamp is what
    /// both go through.
    ///
    /// LANDSCAPE ONLY — a SCOPE decision, not a claim that portrait is fine. Portrait overlaps too (the file
    /// header has the measurements), and it is left untouched here because reserving there moves the
    /// toolbar's resting place for every photographer on every clip, which is a decision to be taken rather
    /// than assumed. The original scoping rationale — "portrait already clears, don't make the pill jump" —
    /// was based on arithmetic that the device disproved, and it is recorded here as wrong rather than
    /// repeated.
    ///
    /// `max` rather than `+`, because `band` already contains the safe inset: adding would double-count it,
    /// and `max` also guarantees this can only ever push the toolbar DOWN, never up into the Island.
    ///
    /// - Parameters:
    ///   - topSafeInset: the device-true top safe-area inset (0 in landscape on an Island phone).
    ///   - isRecording: a clip is rolling.
    ///   - showsElapsedTimer: this capture mode draws the countdown at all — Video does, Live does not
    ///     (`CaptureModeRouting.showsRecordingElapsedTimer`). Gated on the SAME flag that decides whether
    ///     the HUD is mounted, so we can never reserve a band for a HUD that is not there.
    ///   - orientation: derived from the glass, via `PillOrientation.from(safeFrame:)` — never
    ///     `UIDevice.orientation`, which lies during transitions and face-up.
    static func reservedTopInset(topSafeInset: CGFloat,
                                 isRecording: Bool,
                                 showsElapsedTimer: Bool,
                                 orientation: PillOrientation) -> CGFloat {
        guard isRecording, showsElapsedTimer, orientation == .landscape else { return topSafeInset }
        return max(topSafeInset, band(topSafeInset: topSafeInset))
    }
}
