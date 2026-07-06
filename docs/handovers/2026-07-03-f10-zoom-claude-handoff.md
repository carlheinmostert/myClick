# F10 Stream Pinch Zoom Claude Handoff

## Table of Contents

- [Context](#context)
- [Objective](#objective)
- [Requirements To Preserve](#requirements-to-preserve)
- [Video Repro History](#video-repro-history)
- [What Has Already Been Tried](#what-has-already-been-tried)
- [Files To Inspect](#files-to-inspect)
- [Investigation Guidance](#investigation-guidance)
- [Wave Board Status](#wave-board-status)
- [Verification Plan](#verification-plan)
- [Claude Instructions](#claude-instructions)
- [Claude Findings / Changes](#claude-findings--changes)

## Context

- Repo/worktree: `/Users/chm/dev/myClick`
- Branch: `feat/stream-photo-triage`
- Working tree state: intentionally dirty, with many uncommitted Stream triage changes already present.
- Do not commit unless Carl explicitly asks.
- Do not modify unrelated app code.
- This is an operational handoff, not product/library documentation. If it stays under `docs/handovers`, do not add it to `docs/library/library.json`.

Carl wants Claude Fable/Claude brought into this branch as an independent debugger for the recurring F10 Stream pinch zoom issue. Treat the current code as in-progress branch work, not as clean mainline.

## Objective

Debug and fix F10 multi-column pinch zoom in Stream.

Carl reports that F10 remains sticky/jumpy even after multiple fixes. After the latest deploy, the current symptom is basically the same reaction: live zoom has improved in places, but release/settling behavior still appears wrong and can snap back toward the grid instead of ending where his fingers stopped.

## Requirements To Preserve

### F10 Target Behavior

Multi-column pinch zoom-in from grid must:

- Respond smoothly and proportionally to finger movement.
- Progress through the column rungs toward one-column.
- Settle where the user ended the gesture.
- Avoid requiring huge 3-4 cm finger movement.
- Avoid under/overshoot.
- Avoid snapping back to 4 columns after the user has pinched in.

### F9 Must Not Regress

F9 is currently passing and must stay passing:

- First pinch-out from zoomed/focus should snap back to fit/one-up and stop.
- A secondary gesture should continue zooming out after that first snap.

## Video Repro History

1. `/Users/chm/Downloads/ScreenRecording_07-03-2026 15-00-40_1.MP4`
   - User notes: sticky, needs huge finger movement, suddenly jumps to one column without lifting, zoom out snaps `3 -> 4`, phone hot, feels race-condition/non-responsive.

2. `/Users/chm/Downloads/ScreenRecording_07-03-2026 15-22-46_1.MP4`
   - User notes: live zoom significantly smoother, one continuous open/close gesture; user stops around 2 columns, then it jumps back to 4.

These videos are local repro artifacts. If available in the current environment, use them to compare the actual device behavior against the mental model implied by the tests.

## What Has Already Been Tried

### First F10 Deep Dive

The first root-cause claim was that F10 suffered from incremental per-frame SwiftUI `MagnificationGesture` math plus expensive collection-grid update churn.

Changes touched files including:

- `ios/MyClick/StreamingUI/Stream/StreamView.swift`
- `ios/MyClick/StreamingUI/Stream/StreamZoomLadder.swift`
- `ios/MyClick/StreamingUI/Stream/StreamViewModel.swift`
- `ios/MyClick/StreamingUI/Stream/StreamGridView.swift`
- `ios/MyClickTests/Stream/StreamZoomLadderTests.swift`
- Related Stream zoom tests.

This improved live smoothness but did not fix the release snapback.

### Second Pass

The second root-cause claim was that the final `.onEnded` magnification was being dropped.

Changes touched files including:

- `ios/MyClick/StreamingUI/Stream/StreamView.swift`
- `ios/MyClick/StreamingUI/Stream/StreamViewModel.swift`
- `ios/MyClickTests/Stream/StreamWave2Tests.swift`

Focused tests passed and the build was deployed, but Carl says the same reaction persists on device.

### Important Prior Note

A prior worker noted that live collection-grid zoom routes through the outer SwiftUI magnification gesture. The old UIKit pinch recognizer is disabled. This may be important when comparing tests to the real device path.

## Files To Inspect

Start with:

- `ios/MyClick/StreamingUI/Stream/StreamView.swift`
- `ios/MyClick/StreamingUI/Stream/StreamGridView.swift`
- `ios/MyClick/StreamingUI/Stream/StreamViewModel.swift`
- `ios/MyClick/StreamingUI/Stream/StreamZoomLadder.swift`
- `ios/MyClickTests/Stream/StreamZoomShrinkTests.swift`
- `ios/MyClickTests/Stream/StreamWave2Tests.swift`
- `ios/MyClickTests/Stream/StreamZoomLadderTests.swift`

Also inspect any gesture helpers, gesture-state wrappers, collection view update adapters, or zoom/focus mode code that writes to the same state.

## Investigation Guidance

Do not just tune constants again.

Verify the actual device path against the tests. The existing tests may validate the pure zoom ladder/state math without exercising the real SwiftUI plus `UICollectionView` gesture interaction, publication timing, layout invalidation, or animation behavior.

Things to actively look for:

- Competing gesture/state writers during the same pinch.
- Stale published zoom values being read at release time.
- Layout invalidation resetting the rung or column count.
- Collection view update cycles during pinch overwriting live zoom.
- Scroll, slider, iris, focus, or overlay interactions that can intercept or reset gesture state.
- Haptic or animation side effects that schedule a later state write.
- Performance heat/frame drops causing coalesced gesture values or delayed `.onEnded` handling.
- Any reset/override path that writes back to 4 columns after the live pinch reaches 3 or 2.

Consider adding explicit debug instrumentation/logging around:

- Pinch begin/change/end.
- Raw and cumulative magnification.
- Start zoom/rung at gesture begin.
- Live target zoom/rung during gesture.
- Published zoom/rung.
- Settled rung at gesture end.
- Collection-grid update calls and layout invalidations.
- Any reset or override that writes zoom/columns during or immediately after the pinch.

Keep diagnostics gated/dev-only and easy to remove.

If the current implementation has multiple owners of zoom during a gesture, consider replacing it with a deterministic pinch begin/change/end state machine with a single owner of zoom until the gesture fully settles.

## Wave Board Status

Target F status around this issue:

- F1: pass
- F4: pass
- F5: pass
- F6: pass
- F7: pass
- F8: pass
- F9: pass
- F10: fail
- F11: pass

F10 is the main blocker.

Unrelated but open: issue `#605` about toolbar hidden/loved exclusive filters. Mentioned only so it does not get confused with this task.

## Verification Plan

Run focused tests around Stream zoom and wave behavior, especially:

- `StreamZoomShrinkTests`
- `StreamWave2Tests`
- `StreamZoomLadderTests`
- Any new tests added for the actual failing state transition.

Then deploy to device if Carl asks for/approves an installable build.

On-device retest:

- F10: slow continuous pinch from `4 -> 3 -> 2 -> 1`, release around each intermediate target, and verify it settles where the fingers ended instead of snapping back to 4.
- F10: one continuous open/close gesture like the latest video, stopping around 2 columns, and verify it does not jump back to 4.
- F9 sanity: from zoomed/focus, first pinch-out snaps back to fit/one-up and stops; a secondary gesture continues out.

## Claude Instructions

When done, update this handoff document with a `Claude findings / changes` section containing:

- Root cause.
- Files changed.
- Tests/builds run.
- Deploy status.
- Any residual risk.

This is required so GPT can pick up from the same place without redoing the investigation.

## Claude Findings / Changes

_Filled in by Claude (Fable), 2026-07-03._

### Root cause

**The device was never running the code the two prior fixes targeted.** Frame-by-frame analysis
of the second repro video (`15-22-46`) proves the phone is rendering the **legacy eager
`LazyVStack` grid**, not the `UICollectionView` grid:

- The settled post-release grid is 4 columns of square cells spanning ~319pt with a ~60pt right
  gutter — the eager grid's left-packed `4 x 76pt + 5pt` layout. The CV grid's justified layout
  row-fills the full 382pt content width with `round(continuousColumns)` = 5 columns at that
  position.
- A pixel-scanline measurement of the 2-column hold frame (t=10.0s) shows two **134pt square**
  cells left-packed from x=10 with a ~100pt right gutter — the eager `ClusterBlock` at
  rungPosition ~0.81. CV masonry would render two 188.5pt-wide true-aspect columns.
- The release flashes **"Big photos"**. Only `settleZoomToNearestRung()` (and `stepZoom`) flash
  the size-word readout; both grid-path settles flash the "N across" column count. That flash is
  the fingerprint of the legacy settle.

So: `AppSettings` "Stream grid (UICollectionView)" (Settings > Developer) is persisted **OFF** on
Carl's phone (default is ON; it was presumably flipped during earlier debugging, e.g. the E2
beans-hide sessions, and left off). With the flag off, `StreamView.useGridFeed == false`, and the
pinch `.onEnded` fell into its **legacy branch**: `model.settleZoomToNearestRung()` — an animated
snap of the continuous scale to the nearest **integer rung**.

The geometry is what turns that snap into F10's exact symptom. On a 402pt-wide phone
(feedWidth 382), the entire multi-column experience is compressed into rungPosition 0.5–1.0:
2 columns ≈ pos 0.63–0.84, 3 columns ≈ 0.84–0.90, 4 columns from ≈ 0.90. Rung 0 is the Feed 1-up
and **rung 1 is the 4-across contact sheet** — there is no integer rung anywhere inside the
2–3-column band. So a release at 2 or 3 columns rounds to rung 1 and flies back to 4 columns
(release below pos 0.5 collapses to 1-up instead). Both prior fixes (cumulative gesture math,
final `.onEnded` magnification) landed in the `useGridFeed == true` branch, which never executes
on this device — which is why "the same reaction persists" after each deploy. The live-zoom
improvement WAS real because `.onChanged` drives `model.applyCumulativePinch` on both paths.

Video 1's heat/stickiness ("phone hot, race-condition feel") is consistent with the eager path
too — it re-renders the SwiftUI grid every pinch tick, the exact thermal bug the CV grid rebuild
was built to kill.

### Fix

One settle for both render paths. `StreamView`'s pinch `.onEnded` no longer forks on
`useGridFeed`: it always applies the final cumulative magnification and settles no-snap
(`model.settleCumulativePinch`), exactly where the fingers ended. If no `.onChanged` tick ever
drove the model (`pinchBaseScale == nil`, e.g. a two-finger tap), nothing settles and no readout
flashes. `settleZoomToNearestRung()` itself is retained (it has its own unit tests and non-release
callers) — it just never runs on pinch release any more.

### Files changed

- `ios/MyClick/StreamingUI/Stream/StreamView.swift` — `.onEnded` settle branch collapsed to the
  single no-snap cumulative settle (with a root-cause comment).
- `ios/MyClickTests/Stream/StreamWave2Tests.swift` — two F10 regression tests at the exact device
  geometry (feedWidth 382): `test_F10_releaseInTwoColumnBand_staysAtTwoColumns_deviceGeometry`
  (release in the 2-column band stays at 2 columns, scale untouched, readout is "2 across") and
  `test_F10_legacyNearestRungSnap_isTheFourColumnFlyback_documented` (pins that the 2-column band
  rounds to rung 1 = the 4-across sheet — the geometry that made the legacy settle the bug).

### Tests / builds run

`xcodegen generate`, then focused simulator run (iPhone 17 Pro):
`StreamWave2Tests` (incl. the two new F10 tests), `StreamZoomShrinkTests`,
`StreamZoomLadderTests`, `StreamViewModelViewTimeTests`, `FocusModeLogicTests` (F9 logic) —
**all passed** (`** TEST SUCCEEDED **`).

### Deploy status

**Not committed** (per handoff instructions) — working tree changes only, on
`feat/stream-photo-triage` in `/Users/chm/dev/myClick`. **Deployed to iPhone CHM on Carl's
request 2026-07-03 ~16:14 as build 1193** (Debug, `camera.myclick.ios.dev`, ASC-key signing +
`devicectl` install/launch). NOTE: the build number stamps from the git commit count and the fix
is uncommitted, so 1193 does NOT uniquely identify a binary containing the fix — the on-release
flash text does ("N across" = fixed settle; a size-word flash = legacy snap).

### On-device retest plan (when a build is approved)

1. F10: slow pinch 4 -> 3 -> 2, release at each — must settle where released; flash must read
   "N across" (a "Big/…photos" flash means the legacy settle ran — regression tell).
2. F10: the video-2 gesture (continuous open/close, stop ~2 columns, lift) — no fly-back to 4.
3. F9 sanity: from Focus, first pinch-out snaps to fit and stops; second gesture continues out.
4. Then flip Settings > Developer > "Stream grid (UICollectionView)" **ON** and repeat 1–3 on the
   CV grid (the intended default path — also fixes the pinch-tick heat).

### Round 2 (same day) — Carl's on-device feedback on the first fix

Feedback on the first deployed fix: 2-column release works ("for the first time"); **3-column
release still broke**; and one-finger scrolling the 4-column grid is "a little janky".

**3-column root cause — lift-off noise.** The first fix re-applied the final `.onEnded`
magnification at release (`settleCumulativePinch`). But the fingers roll ~2–7% of travel as they
leave the glass, and at feedWidth 382 the 3-column band is only ~4% of finger travel (pos
0.843–0.948; the 2-column band is ~8%, which is why 2 survived). A 3% lift roll replayed at
release moves a held pos 0.87 (3 columns) to pos 0.95 (4 columns). Fix: release is **screen
truth** — the last `.onChanged` tick already wrote the scale the user is looking at, so `.onEnded`
now calls `settleZoomNoSnap` only (persist + flash; no scale write of any kind).
`settleCumulativePinch` was REMOVED from the model so the noise-replay can't be re-wired; its two
Wave2 tests (which pinned the now-dead design) were replaced.

**Readout honesty (#607, pulled into scope).** The "N across" flash was `floor(continuousColumns)`
but the collection grid's >=3-column justified zone packs `max(3, round(...))` — at rung 1 on a
402pt phone that flashes "4 across" while rendering 5, corrupting F10 verification (the flash is
the test oracle). `zoomReadout` now reports the packed count via a new
`StreamViewModel.renderedColumns(feedWidth:)` — round on the CV justified zone, floor on the
eager grid and the <=2-column masonry zone.

**Scroll jank — filed, not fixed here.** On the CV path every `scrollViewDidScroll` frame walks
`layoutAttributesForItem` for EVERY item in EVERY applied section (`publishVisibleBlocks`) and
fires two model publishes, each re-entering `updateUIView` (snapshot fingerprint + aspect-map
compares) and scheduling another deferred spine publish — an O(feed) walk times an update echo,
per frame. Filed with candidate fixes as a bare TRIAGE issue (see the issue tracker; filed from
this session).

Round-2 files changed:
- `ios/MyClick/StreamingUI/Stream/StreamView.swift` — `.onEnded` now ignores the gesture's ended
  value entirely; settles screen truth via `settleZoomNoSnap`.
- `ios/MyClick/StreamingUI/Stream/StreamViewModel.swift` — `settleCumulativePinch` removed (note
  left in place); `zoomReadout` routes through new `renderedColumns(feedWidth:)`.
- `ios/MyClickTests/Stream/StreamWave2Tests.swift` — the two ended-value settle tests replaced
  with the screen-truth contract; new `test_F10_liftOffNoiseAtRelease_cannotKickThreeColumnsBackToFour`
  (documents the 3% lift-roll geometry) and `test_zoomReadout_reportsThePackedColumnCount_perRenderPath`.

Round-2 tests: same five focused suites, all passed (`** TEST SUCCEEDED **`).
Round-2 deploy: rebuilt + installed + launched on iPhone CHM ~16:25 (still stamps build 1193 —
no commits were made; identify the round by the release flash reading "N across" AND 3-column
release holding).

### Round 3 (same day) — Carl: fix the scroll jank now + retire the legacy grid toggle

Carl confirmed 2- AND 3-column release now hold (3-col "finicky to reach" — that is the ladder
geometry, see the linearity proposal below/#606). He asked for two things in-session: fix the
4-column scroll jank, and remove the Developer grid toggle he never knew existed ("confirm we're
only on the new one").

**Legacy grid toggle RETIRED.** `AppSettings.streamUseCollectionViewGrid` (+ stored key + statics),
the Settings > Developer toggle row, and `StreamViewModel.useCollectionViewGrid` are all deleted.
`useGridFeed` is now `!entitlementGated && !heartFilterEmpty` — the `UICollectionView` grid is the
ONE photo render path on every device regardless of any previously-persisted flag value (this also
un-sticks Carl's phone without touching Settings). The eager `feed` branch survives ONLY to render
the entitlement-gate / heart-empty states (`visible` is empty there; no photo grid mounts).
`renderedColumns` dropped its path branch (always the packed round-in-justified-zone count now).
Dev-flag unit tests removed with the flag.

**Scroll jank (#608) — three structural fixes, all landed:**
1. `StreamGridLayout` now folds per-section UNION RECTS once per `prepare()`
   (`sectionRect(at:)`); `publishVisibleBlocks` reads those instead of calling
   `layoutAttributesForItem` for every item in every section on every `scrollViewDidScroll`
   frame — per-frame cost drops from O(all items) to O(sections).
2. `clusters()` is MEMOIZED on the exact visible id order (the complete cache key — clustering
   depends only on ids + immutable per-id `uploadedAt`s). The spine re-render + `updateUIView`
   section rebuild were re-running the full gap-clustering several times per scroll frame.
3. The deferred `publishSpineState` from `updateUIView` is COALESCED (one pending per runloop
   turn) instead of a fresh `DispatchQueue.main.async` + `layoutIfNeeded` per `@Published`
   mutation, and `gridScrollOffsetMinY` gained a 2pt deadband (its only reader is the E1
   scroll-reveal detector) — together these break the per-frame publish echo.

Round-3 files: `StreamGridLayout.swift`, `StreamGridView.swift`, `StreamViewModel.swift`,
`StreamView.swift`, `AppSettings.swift`, `SettingsView.swift`; tests in
`StreamGridLayoutTests.swift` (section-rect + clusters-memo regression tests added),
`StreamGridViewTests.swift` (dev-flag tests removed), `StreamWave2Tests.swift` (readout test
single-path). All seven focused suites pass (`** TEST SUCCEEDED **`). Deployed to iPhone CHM
~16:45 (build still stamps 1193 — uncommitted).

**Linearity (Carl's ask, NOT built — awaiting his go):** proposal is to make
`StreamLayoutEstimate.cellSize` log-linear across the whole range (equal finger travel = equal
relative size change) + retune the cumulative gain, replacing today's two-segment linear ramp
that crams every column transition into rungPosition 0.63–1.0. This is #606; it changes the whole
zoom feel and the rung-endpoint tests, so it needs Carl's explicit go (offered: a trackpad-pinch
browser playground to feel curves first, per the prototype-off-device discipline).

### Round 4 (same day) — Carl's go on the linearity remap (#606, option "build it")

`StreamLayoutEstimate.cellSize(forRungPosition:feedWidth:)` is now ONE LOG-LINEAR curve across the
whole ladder: `size(pos) = feedWidth · (minCell/feedWidth)^(pos/12)` — equal pinch travel = equal
relative size change (the "linear feel"). Anchors preserved: pos 0 = feed-width 1-up; pos 12 =
exactly the 48pt floor (the zoom-out limit and the coarsest columns-across are unchanged). The old
two-segment linear ramp (76→48 over eleven rungs + 382→76 inside one rung) is gone — the column
stops now spread across the whole pinch range (~15–30mm of travel each at gain 3, vs the ~1.5mm
3-column sliver that made F10 finicky). New band map at feedWidth 382: 2 cols ≈ pos 4.09–6.51,
3 cols ≈ 6.51–8.25, 4 cols ≈ 8.25–9.62, coarsest = 7 across (unchanged).

The gesture gain is now `StreamZoomScale.cumulativeGain` (was a hardcoded 1.85, now default 3.0),
live-tunable via a new Settings > Developer "Stream zoom gain" slider (1.5–5.0, persisted,
`AppSettings.streamZoomGain`, applies to the next pinch). Unit tests pin the gain explicitly so a
device-tuned value can never skew them.

Also note: the no-width `cellSize(forRung:)` legacy wrapper now anchors its ceiling at the 76pt
constant (production is width-aware everywhere; the wrapper is effectively test-only). The
`-StreamingUIGridPos` sim seed values changed meaning — 2-up masonry now sits at ~pos 5.3, the
justified zone at ~pos 8.5–12 (the old 0.7 / 4.0 examples are stale).

Round-4 files: `StreamLayoutEstimate.swift` (the curve), `StreamZoomLadder.swift` (gain),
`AppSettings.swift` + `SettingsView.swift` (the slider), and geometry re-pins across
`StreamZoomShrinkTests` (log-linear ratio contract replaces the 76-at-rung-1 anchor; width-aware
expectations), `StreamZoomLadderTests` (new band positions + pinned gain),
`StreamWave2Tests` (F10 tests re-pinned; lift-noise test now doubles as a band-width proof),
`StreamGridLayoutTests` (justified-zone positions). All seven suites pass; deployed to iPhone CHM
~17:00 (still build 1193, uncommitted).

### Round 5 (same day) — gain default locked at Carl's on-glass pick

Carl tuned the Developer slider on device and picked **2.0** (3.0 felt too fast). Baked in:
`StreamZoomScale.cumulativeGain` and `AppSettings.defaultStreamZoomGain` now default 2.0 (slider
reset button matches). Unit tests pin their own gain explicitly, so no test changes beyond comment
wording. Verified compiling + passing. NOTE: the binary deployed on iPhone CHM predates this
default flip, but Carl's device has the slider PERSISTED at 2.0, so on-device behaviour is
identical to the shipped default.

## Taking over from here (for the next agent — read this first)

**Where the work is.** Everything lives in the working tree of `/Users/chm/dev/myClick` on branch
`feat/stream-photo-triage`, **UNCOMMITTED** (per this handoff's original rules). Two layers are
intermixed in the dirty tree: (a) Carl's pre-session Stream-triage changes (FocusModeLogic/
FocusModeView/StreamHide/StreamDisplayCacheStore/ViewTimeSampler/Theme + tests — untouched by this
session's rounds except where files overlap), and (b) this session's five rounds (StreamView,
StreamViewModel, StreamGridView, StreamGridLayout, StreamZoomLadder, StreamLayoutEstimate,
AppSettings, SettingsView + the Stream test suites). They overlap in StreamView/StreamViewModel/
StreamGridView/StreamWave2Tests, so they can NOT be split into separate clean commits. This doc
itself is untracked — commit it with the code or it does not travel. (The session ran from a
worktree named `claude/priceless-hopper-f8094c`; NO work landed on that branch — it was only the
session's sandbox. Ignore it.)

**Current invariants (do not regress):**
1. ONE photo render path — the `UICollectionView` grid. The legacy eager grid + its Developer
   toggle + `useCollectionViewGrid` are deleted; the eager `feed` branch renders only the
   entitlement-gate / heart-empty states.
2. Pinch release is SCREEN TRUTH — `.onEnded` calls `settleZoomNoSnap` only. Never re-apply the
   gesture's ended magnification (lift-off finger roll) and never rung-snap on release.
3. The size ramp is LOG-LINEAR (`StreamLayoutEstimate.cellSize`) — equal travel = equal relative
   size change; anchors: pos 0 = feedWidth 1-up, coarsest = 48pt floor. Gain default 2.0
   (`StreamZoomScale.cumulativeGain`, Developer slider "Stream zoom gain").
4. The release flash ("N across") reports the PACKED column count (`renderedColumns`) — it is also
   the on-device oracle for which settle ran.
5. Scroll perf: layout-owned per-section union rects, memoized `clusters()`, coalesced spine
   publish, deadbanded `gridScrollOffsetMinY`. Keep scroll-frame work O(sections).

**Verify:** `cd ios && xcodegen generate`, then the seven suites on the iPhone 17 Pro sim:
`StreamWave2Tests, StreamZoomShrinkTests, StreamZoomLadderTests, StreamViewModelViewTimeTests,
FocusModeLogicTests, StreamGridLayoutTests, StreamGridViewTests` — all green as of round 5.
Device recipe: source `~/.config/myclick/asc.env`, `xcodebuild -destination 'generic/platform=iOS'
-derivedDataPath DerivedDataDevice -allowProvisioningUpdates -authenticationKey…`, then
`xcrun devicectl device install app --device 6674E9EC-4824-575C-B891-6366AA311FB7 …` + launch
`camera.myclick.ios.dev`.

**Open threads:**
- Wave board: F10 informally verified by Carl through round 4 (2- and 3-column release hold; he
  tuned the gain to 2.0). Formal board flip to pass is his call after a retest on this tree state.
- Issues: #606 (ladder), #607 (readout), #608 (scroll jank) are all FIXED IN THIS WORKING TREE —
  comment + close them when this lands. #604 (pinch-feel symptom report) is very likely resolved
  by #606's fix — verify then close. #605 (toolbar hidden/loved filters) is unrelated — untouched.
- Sim seeds: `-StreamingUIGridPos` example values from before the ramp change are stale (2-up
  masonry now ≈ pos 5.3, justified zone ≈ 8.5–12).
- The persisted coarse-zoom bridge maps to different sizes on the new ramp — a one-time visual
  shift on first launch after upgrade, by design.

### Residual risk / notes

- **Carl's phone is on the legacy grid.** Recommend flipping the Developer toggle back ON after
  verifying the fix on both paths; the eager path remains the thermal hog.
- **Ladder geometry (both paths, follow-up filed):** all column transitions live in pos
  0.63–1.0 while eleven rungs above only shrink cells 76pt->48pt (~4.8->7.3 columns). Zooming out
  more than ~1 column change per gesture needs an impossible finger travel — the residual
  "sticky / huge movement" feel. Fixing this means remapping scale->cell-size (perceptual, e.g.
  log-linear), not tuning gains.
- **CV-grid readout mismatch (follow-up filed):** the "N across" flash uses `floor(columns)`
  while the justified layout packs `round(columns)` — near rung 1 it can flash "4 across" while
  rendering 5.
- The `zoomReadout` "N across" flash doubles as the on-device diagnostic for which settle ran —
  no extra instrumentation was added.
