# Handover — Stream feature wave (build 1034) + the next feedback stack

*2026-06-30. For the session that picks up next. The wave is built and on Carl's phone; a fresh feedback stack is fully specced but NOT yet built. **First action next session: build the next deploy bundling the gate + the whole stack, install it, and hand Carl a test list.** Carl explicitly asked to "continue where we left off and immediately start the next build."*

## Table of contents

- [TL;DR](#tldr)
- [What is on the phone right now (build 1034)](#what-is-on-the-phone-right-now-build-1034)
- [Branches in play](#branches-in-play)
- [The build queue (fully specced this session — just build it)](#the-build-queue-fully-specced-this-session--just-build-it)
- [Deploy plan for next session](#deploy-plan-for-next-session)
- [Carried-forward 1034 test list](#carried-forward-1034-test-list)
- [Watch-outs / hard-won lessons](#watch-outs--hard-won-lessons)
- [References](#references)

## TL;DR
Six Stream features were built in parallel branches, integrated into `integ/stream-feature-wave`, sim-green (1829 tests), adversarially reviewed (0 must-fix), and shipped to Carl's iPhone as **build 1034** (`.dev`, bundle `camera.myclick.ios.dev`). A seventh — the Focus **gate** (item 14) — is coded on `feat/focus-gate` (55/55 focus tests) and owed into the next build. Carl then ran a feedback round and stacked **7 new build items + 2 tweaks + 1 bug**, all design-locked below. Nothing from the new stack is built yet. Next session: bundle the gate + the stack into one combined branch, device-build, install, give Carl a test list (carry forward the un-ticked 1034 items).

## What is on the phone right now (build 1034)
`.dev` build of `integ/stream-feature-wave` @ `ae0fe723`. Contains the **zoom rebuild** (every photo renders at every zoom via an eager non-lazy `ClusterBlock` grid; the stale-view `BucketScrollID` fix; the two-viewport hard handle cap so the thumb can never exceed the track; bucket colour = MAX hottest member, not average) **plus 6 features**: (13) pinch `.simultaneousGesture` fix, (8) rung-scaled thumbnails 76→48pt, (9) CoreMotion `deviceNotFlat` ViewTime gate, (7) Heart Slice A (favourite `Bool?` on `DisplayCacheRecord`, dark-red ViewTime fill, shared `StreamSettings.keepThresholdSeconds=30` dial driving both the heart brim and `ViewTimeHeatmap.fullyHotSeconds`, heart filter on the pill), (11) `MatrixBackdrop` glyph-rain, (12) Focus mode (`FocusModeLogic`/`FocusModeView`, double-tap or pinch-out-past-Feed entry, browse-vs-pan gate). The heatmap is the tuner-locked **red** model (hotColour `#FF0000`, fullyHotSeconds 29→now the shared 30, gamma 2.45, floor 0.23, pure-absolute, red glow). Build number reads 1034 on the viewfinder (CFBundleVersion in the binary still reads `1` — the known #128 cosmetic gap, not a regression).

## Branches in play
- `integ/stream-feature-wave` @ `ae0fe723` — the combined build 1034 base. Off build 1023 (`e327455b`).
- `feat/focus-gate` — item 14, coded + pushed, off `ae0fe723`. Hard lift-and-re-pinch detent at the Feed↔Focus seam, rails BOTH sides, distinct heavy `Haptics.boundaryGate()` (.heavy@1.0). Pure gate state machine in `FocusHandoff`. Folds into the next build.
- The 6 individual feature branches (`feat/pinch-zoom-gesture-fix`, `feat/zoom-shrink-thumbnails`, `feat/heart-slice-a`, `feat/viewtime-horizontal-pause`, `feat/stream-matrix-backdrop`, `feat/focus-mode`) are already merged into the integ branch — historical, no longer needed.
- The dead overnight-agent WIP is in a git stash (`dead-agent-wip`) on the `ts-feature` worktree — superseded, ignore.

## The build queue (fully specced this session — just build it)
All design decisions are LOCKED. Build order: gate (14) folds in first, then 1, 2, 3, 4, 5; the heatmap/backdrop/animation tweaks ride along.

1. **Heart 100% pump** — when a heart reaches full (by dwell crossing the 30s threshold OR a manual tap), a one-shot celebratory pulse: 3 quick beats, subtle scale ~1.0→1.15→1.0 springy, ~0.4–0.5s, light haptic on the first beat, then settles. Fires ONCE on the transition to full, never loops. (On the right side of "gamify closure, never engagement" — it's a completion signal.)
2. **Day token on sub-day bucket labels** — at sub-day zoom the header shows only a time range ("8:52–8:59"), ambiguous across days. When the feed spans >1 day, prefix the day: "Today · 11:16–11:17", "Yesterday · 8:52–8:59", short date "Mon 23 · …" once older.
3. **Zoom = ONE continuous photo-size ramp (Feed = 1-up).** Replaces the muddled two-axis model. Column count / photo size is the single continuous pinch axis: pinch in → fewer columns, bigger photos → …3-up → 2-up → **1-up which IS Feed** (no separate Feed mode, no cliff). Pinch out → more columns, smaller photos → down to the 48pt floor (= max zoom-out). **The time-grouping period coarsens as photos shrink** (one axis controls both size AND grouping density). **Subsumes item 8** (its 76→48 shrink becomes the bottom of this fuller ramp). Time-section headers (with the item-2 day token) stay so chronology is legible.
4. **Peek mode** — when select-mode is OFF, **tap a photo** (does NOT select) → it pops to **feed-size ABOVE the grid**, grid behind goes hazy with a frosted/glass effect (`.ultraThinMaterial`). Swipe up/down **flips through the grid's photos** staying in peek (use the item-13 slide animation). The peeked photo keeps its **heart** and accrues **ViewTime EXCLUSIVELY** (only it, since it's the sole focus). **Tap out → back to the zoomed-out grid (zoom level preserved).** **Double-tap OR pinch-into-peek → Focus mode (item 12).** So: tap=peek, double-tap/pinch=focus.
5. **Select mode** — a TOGGLE on the action toolbar (`FloatingToolPill`, alongside the heart filter). When ON, a tap **multi-selects** photos (for download + other batch actions) instead of peeking; when OFF, tap peeks. **Batch download = the leak boundary** → require a confirm ("Save N photos to your library?") before developing to Apple Photos (it syncs to iCloud, irreversible, revocation can't reach it). A single deliberate download from a peek stays one-tap.
11. **(tweak) Matrix backdrop — double the brightness.** Carl: cool but too subtle. Roughly double the opacity ceiling (~0.16 → ~0.32).
13. **(tweak) Focus browse animation.** Browse works; add a standard slide: current photo exits out the TOP, next slides in from the BOTTOM. Nothing fancy.
- **(remove) Focus-mode close cross.** Remove the little X / close button at the top of the Focus screen (`FocusModeView`) — Carl doesn't want it. Exit stays via the continuous pinch-in (with the gate) and swipe-down-to-dismiss.
- **(bug) Heart level shifts in Focus mode.** Carl (unsure if reported before): in Focus mode the heart's level shifts. Verify the exact symptom on device, then make the heart in Focus show the SAME fill/level as in the grid (consistent). Flag for confirmation.
14. **Focus gate** — already coded on `feat/focus-gate` (above); fold it in. Device-feel verify the wall-stop + the heavy haptic weight.

Also live as a standing behaviour (memory, not a build): **re-surface the test list after any chat tangent** during a test session (see `feedback_resurface_test_list_after_chat`).

## Deploy plan for next session
1. New combined branch off `integ/stream-feature-wave` (1034). Merge `feat/focus-gate`. Implement items 1, 2, 3, 4, 5 + the 11/13 tweaks + the heart-level fix. Item 3 (the size ramp) is the biggest and underpins item 4 (peek goes feed-size) — do it carefully; it reworks the zoom/`ClusterBlock`/`StreamLayoutEstimate` rendering.
2. xcodegen + sim build + full test suite green. Adversarially review the new gesture/zoom code (peek vs focus vs select-mode tap arbitration is the risk).
3. Device build + install to iPhone CHM (17 Pro, id `6674E9EC-4824-575C-B891-6366AA311FB7`), report the build number.
4. Hand Carl a test list that carries forward the un-ticked 1034 items below + the new features.
Keep builds FOCUSED — if the bundle is too big, split (lesson: the overnight mega-build stalled). Consider building item 3 (the zoom ramp) as its own slice first since it's foundational and high-risk, then the peek/select on top.

## Carried-forward 1034 test list
Carl tested some of 1034 and gave feedback on #11 (backdrop too subtle) and #13 (browse needs animation). Re-offer the rest in the next test list: zoom Z1–Z4 (all photos render / 1-week grid / handle capped / bucket glows by hottest), pinch-changes-zoom, shrink 76→48, flat-pause, heart tap/fill/filter, focus enter/browse/exit, and the tap-arbitration (double-tap vs single-tap vs heart-tap) + new peek/select behaviour once built.

## Watch-outs / hard-won lessons
- **Background agents can stall SILENTLY for hours with no completion notification.** Verify liveness by output-file mtime + whether commits advanced; never say "still building" on assumption. Keep each agent focused — overload caused the stall. (Memory: `gotcha_background_agent_silent_stall_liveness`.)
- **Gesture arbitration is device-only and has burned us repeatedly** (auto-track, pinch starvation). Don't "fix" gesture feel blind — instrument / verify on glass. The peek/focus/select/double-tap/heart-tap stack is dense; arbitration is the top risk.
- **Develop-to-Apple-Photos is the irreversible leak boundary** — gate the batch download with a confirm.
- **Privacy invariants confirmed clean** for the whole wave: heart `favourite` stays in the encrypted sidecar, never synced, never EXIF/XMP, crypto-shredded with the record; no migration/RPC/PROTOCOL change; CoreMotion + backdrop on-device only.
- Docs owed when the wave heads to staging/main: ADR-0022 §7 + data-model §9.3 still describe the pre-red model — refresh them to the red/absolute heatmap + the heart/keepThreshold dial + the zoom-ramp + focus/peek/backdrop when the features land (they ride WITH the feature per the project rule).

## References
Branches: `integ/stream-feature-wave` (build 1034), `feat/focus-gate`. Base build 1023 = `e327455b`. Key files: `ios/MyClick/StreamingUI/Stream/{StreamView,StreamViewModel,FocusModeLogic,FocusModeView,StreamHeart,MatrixBackdrop,ViewTimeHeatmap,ViewTimeSampler,StreamLayoutEstimate,StreamDisplayCacheStore,StreamSettings}.swift`. ADR-0022 (Timeline Spine / ViewTime). Device: iPhone CHM (17 Pro). Build recipe: source `~/.config/myclick/asc.env`, device build `.dev`, devicectl install — run `generate-build-info.sh` BEFORE `xcodegen generate` so the build number stamps correctly.
