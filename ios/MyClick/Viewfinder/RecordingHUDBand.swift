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
// A68 — PORTRAIT IS RESERVED TOO NOW. IT USED TO BE THE KNOWN, UNFIXED HALF OF THIS FILE. Measured live on
// an iPhone 17 Pro simulator (402 x 874 pt, build 2361, re-measured identically on build 2372) with a clip
// rolling in PORTRAIT, BEFORE this change:
//
//     viewfinder.recording.timer   y 129.00, h 32.33   ->  129.00 .. 161.33
//     floating toolbar (46pt)      y 109.33, h 46.00   ->  109.33 .. 155.33     OVERLAP 26.33pt
//
// Only the bottom lip of the capsule showed. The countdown and the start-of-clip haptic are the only two
// signals that a clip is rolling, so in the NORMAL shooting orientation the photographer had neither once
// the shutter had fired. The original A38 scoping — "landscape only, portrait already clears by ~6pt" —
// rested on arithmetic the device disproved; it is recorded here as wrong rather than repeated. Carl's call
// (2026-08-08) is to reserve in portrait as well and accept the toolbar stepping down for the length of a
// clip. He considered and REJECTED moving the countdown down beside the record button: a bigger visual
// change that breaks the convention every camera app follows.
//
// WHY PORTRAIT MISSES BY SO MUCH — it is not the same 9%-of-the-frame arithmetic. The HUD's `.overlay` hangs
// on a view that RESPECTS the safe area, so its top edge already starts at the layout safe inset, and the
// `.padding(.top,)` then adds `max(deviceSafeArea.top, 12) + 8` ON TOP of that. In portrait the HUD is
// therefore inset by the Island TWICE (129 = 62 + 67), which drives it down into the toolbar. In landscape
// both insets are 0, the two agree, and the single-inset arithmetic was exact.
//
// SO `band` MODELS THE DOUBLE INSET: `topSafeInset + topPadding + capsuleHeight`. In landscape the inset is
// 0 and that reduces, term for term, to the shipped and device-verified landscape number (54) — the
// landscape path is not disturbed by a single point. In portrait it returns 160 against a device-measured
// HUD bottom of 161.33.
//
// THE 1.33pt IS A KNOWN, BOUNDED MODELLING ERROR, AND IT IS STATED RATHER THAN HIDDEN. The two insets in
// that sum are not the same number on the device: `deviceSafeArea.top` reads 59 (it is captured from a root
// GeometryReader that `.ignoresSafeArea()`s), while the layout inset the HUD's own container respects reads
// 62. We model both with the one value we actually hold, so the band under-reports the true HUD bottom by
// (layoutInset - deviceInset) - (capsuleHeight - measuredCapsule) = 3 - 1.67 = 1.33pt. It is safe in both
// directions that matter: the toolbar rests 9% INTO the reserved frame (~64pt of slack at the default rest,
// measured at 201.33 against a HUD bottom of 161.33), and even a rest dragged hard to the top clamps to
// band + dropMargin = 164, still below the countdown. `RecordingHUDBandTests` pins both cases against the
// DEVICE-MEASURED band, not against the model, so a future drift shows up as a test failure rather than as
// a toolbar back on the countdown.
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
    /// THE INSET IS COUNTED TWICE ON PURPOSE (A68). The HUD's overlay hangs on a view that RESPECTS the safe
    /// area, so it starts at the layout safe inset, and `topPadding` — which contains the inset again — is
    /// then added on top of that. Modelling only one of the two is what made this file claim, wrongly, that
    /// portrait cleared. In LANDSCAPE the inset is 0 and the first term vanishes, so this returns exactly the
    /// shipped, device-verified landscape band (54) and that path is unchanged.
    ///
    /// Accurate to ~1.33pt in portrait against the device (returns 160, measured 161.33) — see the file
    /// header for where that comes from and why it is safe. It is a RESERVE, not a hit-test: the toolbar
    /// rests well inside the frame this leaves.
    static func band(topSafeInset: CGFloat) -> CGFloat {
        topSafeInset + topPadding(topSafeInset: topSafeInset) + capsuleHeight
    }

    /// THE TOP INSET THE FLOATING TOOLBAR'S SAFE FRAME MUST CARRY.
    ///
    /// Normally that is just the device-true top safe inset — unchanged, so nothing about the toolbar's
    /// resting place moves outside a rolling clip. While a VIDEO clip is rolling it is instead the HUD's
    /// whole band, so `PillFloat.resolveFrame` / `clampCentre` push the bar below the countdown by
    /// themselves — for the default anchor and for a dragged one alike, since the clamp is what both go
    /// through.
    ///
    /// BOTH ORIENTATIONS (A68). It was landscape-only when it shipped, on the stated ground that portrait
    /// already cleared; the device disproved that, and portrait is the normal shooting orientation, so it is
    /// the case that mattered most. THE `orientation` PARAMETER IS GONE rather than left inert: an argument
    /// that no longer changes the answer is exactly the kind of claim-without-effect this file exists to
    /// stop. `band` carries the orientation difference on its own, through the top safe inset — 0 in
    /// landscape, the Island's inset in portrait.
    ///
    /// THE TOOLBAR VISIBLY STEPS DOWN when a clip starts in portrait and back when it stops (default rest
    /// 109.33 -> 201.33 on an iPhone 17 Pro). That is accepted, not overlooked: it happens at the one moment
    /// nobody is reaching for the toolbar, and the alternative is a countdown nobody can read for the length
    /// of the clip.
    ///
    /// `max` rather than `+`, because `band` already contains the safe inset: adding would double-count it
    /// a third time, and `max` also guarantees this can only ever push the toolbar DOWN, never up into the
    /// Island.
    ///
    /// - Parameters:
    ///   - topSafeInset: the device-true top safe-area inset (0 in landscape on an Island phone).
    ///   - isRecording: a clip is rolling.
    ///   - showsElapsedTimer: this capture mode draws the countdown at all — Video does, Live does not
    ///     (`CaptureModeRouting.showsRecordingElapsedTimer`). Gated on the SAME flag that decides whether
    ///     the HUD is mounted, so we can never reserve a band for a HUD that is not there.
    static func reservedTopInset(topSafeInset: CGFloat,
                                 isRecording: Bool,
                                 showsElapsedTimer: Bool) -> CGFloat {
        guard isRecording, showsElapsedTimer else { return topSafeInset }
        return max(topSafeInset, band(topSafeInset: topSafeInset))
    }
}
