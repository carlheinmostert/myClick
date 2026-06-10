# Handoff — Light Table strip mechanics (build 355), next: tune the feel on device (2026-06-09)

> For the next fresh session. **Build 355 is on Carl's iPhone and he is mid-feedback-loop on the "the film opens/closes for every entry and exit" animation model.** Your first move: read this, set up a worktree off `origin/feat/light-table-static`, confirm where Carl is, and continue the stack-and-build loop in section 2. Read the referenced artifacts and memories rather than re-deriving them.

## Table of contents

1. [Where things stand](#1-where-things-stand)
2. [Working agreement with Carl (read this)](#2-working-agreement-with-carl-read-this)
3. [The Light Table as it is now (build 355)](#3-the-light-table-as-it-is-now-build-355)
4. [The locked design — one rule for the strip](#4-the-locked-design--one-rule-for-the-strip)
5. [Deploy recipe (device install)](#5-deploy-recipe-device-install)
6. [Verifying on the simulator — and its hard limits](#6-verifying-on-the-simulator--and-its-hard-limits)
7. [Constraints — do not regress](#7-constraints--do-not-regress)
8. [Open follow-ups + tuning knobs](#8-open-follow-ups--tuning-knobs)
9. [Gotchas (saved as memories)](#9-gotchas-saved-as-memories)
10. [Artifacts](#10-artifacts)

## 1. Where things stand

Building the **Light Table** review surface (issue #153) on branch **`feat/light-table-static`**, open as **[PR #195](https://github.com/carlheinmostert/myClick/pull/195)** -> `staging` (UNMERGED). All this session's work is **pushed** to `origin/feat/light-table-static` (HEAD `097e141`, build 355). The branch also contains a **local merge of `origin/staging`** (the enrolment correction work — PRs #196/#197/#198 — folded in so Carl can test enrolment + Light Table on one device build); that merge is on the branch but does not show in the PR diff (already in the base).

- **Build 355** is installed and running on Carl's **iPhone CHM** (iPhone 17 Pro, iOS 26.5.1). Build number = git commit count (auto-stamped; see section 5).
- Carl has **just received 355** and is testing the strip mechanics (keep close / cut whole-shred / take-back insert) + the reopen fix. **Confirm what he found** — he was about to react when the session ended.
- This session took the Light Table from the static clothesline (build 329) through: the clothesline keep/hang surface, a continuous-35mm **film-strip redesign**, **hand-driven gestures**, a shutter regression fix, several device-only layout fixes, and the **"strip opens/closes for every entry and exit"** animation model. Builds 329 -> 355.

## 2. Working agreement with Carl (read this)

Hard-won process rules. Follow them:

- **Stack feedback; do NOT code until he says "go."** Carl gives several pieces of feedback in a row; collect them into a running numbered list, reflect each back to confirm, and build the whole batch on his explicit **"go"** / **"GO."** He corrected eager coding more than once.
- **Reflect his metaphor/design feedback earnestly** (the darkroom metaphor is rich and specific — the film is *physical*, it opens and closes). Reflect it back before building. Never trivialise it.
- **Build the batch -> ONE device build -> he reacts -> re-stack -> repeat.** First-pass feel is fine; he tunes durations/amounts on device. Report the build number every install.
- **Ask before device installs** — per-session permission (he has given it freely this session, but it is per-session).
- **Delegate the heavy SwiftUI to opus sub-agents** with tight briefs that protect the constraints in section 7; verify the build + suite yourself; Carl validates feel on device.
- **Park scope-expanding tangents** as GitHub issues via the `manage-issues-intake` skill; don't derail the live loop.

## 3. The Light Table as it is now (build 355)

Module: `ios/MyClick/Review/LightTable/` on `feat/light-table-static`. Files: `LightTableView` (the surface + gestures + choreography), `LightTableSession` (model over `EncryptedPocketStore`), `LightTableFrame` (+`FaceBridge`), `NegativeTrimFrame` (the 35mm film frame), `DryingLine` (the clothesline), `ShredStrips` (the cut tear), `DragHint` (the "Keep"/"Cut" word), `LightTableInspectEditor` (zoom + manual face-fix). Wired into `ViewfinderModel`/`ViewfinderView`; nav bar (`MyClickApp` toolbar) hides while the table is up.

Built and on the phone:
- **Clothesline model.** Negatives strip = undecided; a kept negative develops down to a **drying line** of pegged prints; **switch-off is the only commit** (develops the line into Photos, clears it; undecided persist). Take-back = drag a print up off the line.
- **Film-strip redesign.** Reads as ONE continuous 35mm strip: continuous **transparent** sprocket perforations top+bottom (punched via `Canvas` `.blendMode(.destinationOut)` + `.compositingGroup` so the live frosted backdrop shows through the holes); a **black gutter** between butted frames (the frame-line — a real negative is not edge-to-edge); frame numbers on each **photo's top-right corner** (UI-only, never persisted).
- **Hand-driven gestures.** Drag tracks the finger 1:1 in all four directions. The strip pan is `.highPriorityGesture` (this was THE fix for a frozen-during-drag bug — see section 9). KEEP = down, CUT = up, PAGE = sideways; axis-locked; double-tap to inspect (pinch can be flaky now — see section 8). "Keep"/"Cut" drag hints grow in; keep/cut haptics.
- **Shutter regression fixed.** Captures persist to the encrypted pocket OFF the main actor on a serial `PocketWriter` actor (was a redundant 2nd segmentation obscure + full reload on the main thread, blocking rapid fire; serial because `journal.upsert` is a read-modify-write that would otherwise drop a rapid-fire capture).
- **Reopen fix.** `.id(lightTableOpenCount)` on the `LightTableView` mints a fresh surface per open so it re-warms (was reused with stale `activated`/`switchingOff` -> came back invisible).
- **Device-only layout fixes** (the sim hid these): the surface is pinned to the screen width (`GeometryReader` + hard `.frame(width:)`) so the over-wide strip can't shove the power switch / clothesline off the left edge; the Light Table respects the safe area so the power switch sits below the Dynamic Island; the film roll is dead-centred on the full screen.

## 4. The locked design — one rule for the strip

**The film is physical: it OPENS or CLOSES to make/close space whenever a negative enters or leaves, animated continuously with the drag and settling on release; the whole negative travels to/from its destination.** Carl locked this; build 355 implements it. The three transitions:

1. **Keep (down):** strip **closes** behind the descending negative (neighbours slide together, `healProgress = max(keepProgress, cutProgress)`); the whole negative develops down onto the drying line; the next **slides** into centre (`settleNextIntoCentre`), never pops.
2. **Cut (up):** strip **closes** behind it; the **WHOLE negative** — picture AND its film frame — **shreds** into pieces flying off the top (`wholePlateRender` snapshots the entire `NegativeTrimFrame` via `ImageRenderer`; `ShredStrips` slices the full-height plate; nothing intact / no blank frame left behind); next slides in.
3. **Take-back (up off the line):** strip **opens** a gap and the print **inserts** into it (`settleNextIntoCentre` from the entry side), never pops.

Commit settles are slowed to ~0.46-0.52s so the motion reads (Carl had flagged the old commits as "too fast"). All first-pass values — he tunes on device.

## 5. Deploy recipe (device install)

Carl's phone connects over **Wi-Fi/localNetwork** (USB is charge-only). Phone must be **unlocked**. Use `--terminate-existing` on launch — iOS otherwise leaves him on a stale instance (this bit us repeatedly: he kept seeing an old build until force-relaunched). Always have him confirm the build number bottom-right.

```bash
# In a worktree off origin/feat/light-table-static (own worktree — multi-session repo):
git checkout -- ios/MyClick/BuildInfo.swift ios/MyClick/BuildNumber.xcconfig   # drop build-stamp churn (NEVER commit these)
sh ios/scripts/generate-build-info.sh        # build number = git rev-list --count HEAD (auto-stamped; do NOT hand-bump)
cd ios && xcodegen generate                  # .xcodeproj is gitignored/generated
xcodebuild -scheme MyClick -destination 'generic/platform=iOS' -derivedDataPath /tmp/lt-device -allowProvisioningUpdates build
UDID=6674E9EC-4824-575C-B891-6366AA311FB7
xcrun devicectl device process terminate --device "$UDID" camera.myclick.ios 2>/dev/null
xcrun devicectl device install app --device "$UDID" /tmp/lt-device/Build/Products/Debug-iphoneos/MyClick.app   # retry ~5x (flaky tunnel)
xcrun devicectl device process launch --terminate-existing --device "$UDID" camera.myclick.ios
xcrun devicectl device info apps --device "$UDID" | grep camera.myclick    # confirm installed build number
```

Sim build/test: Xcode 26.5, **iPhone 17 Pro**, derived data `/tmp/lt-dd`. Unit suite is **383 tests, 0 failures** at build 355 (`xcodebuild test`). NEVER commit `BuildInfo.swift` / `BuildNumber.xcconfig`.

## 6. Verifying on the simulator — and its hard limits

Two things the sim CANNOT do — verify them on device only:
- **Live drag tracking / drag animations.** The simulator's synthetic swipe emits a touch-down + touch-up but effectively **no intermediate touch-moves**, so `onChanged` never fires for it — a strip looks frozen whether the code is right or wrong, and it still pages on commit. Do NOT trust the sim for gesture-tracking or drag-driven animation. (Carl's **device screen recording** IS a valid diagnostic — extract frames with `ffmpeg`, tile with `ffmpeg ... tile=` / ImageMagick `montage`; a frozen strip during a real drag is the bug made visible.) See [[gotcha_swiftui_drag_starved_by_child_gestures]].
- **Switch-off / develop-to-Photos** (so the reopen path is hard to exercise on the sim).

What the sim IS good for — STATIC layout + the film look. The app **fatal-errors on the sim** (no camera). To eyeball a Light Table layout: temporarily `#if !targetEnvironment(simulator)` the camera assert in `CameraSession.addInput`, seed a few `putUndecided` items in `ViewfinderModel.init` (`#if DEBUG`), set `showReview = true` on `#if targetEnvironment(simulator)`, and (to see the transparent perforations) set a coloured `displayImage`. Build for `iPhone 17 Pro`, `simctl install`+`launch`, dismiss the "Capture failed" alert, then `simctl io ... screenshot` / the **ios-simulator MCP** `ui_describe_all` (gives exact element frames — this is how the off-screen power button at x=-271 was found). **REVERT all sim hacks before committing** (grep `TEMPSIM`). See [[gotcha_lighttable_sim_visual_repro]].

## 7. Constraints — do not regress

- **`.highPriorityGesture` on the strip pan** — do NOT revert to `.gesture`; that is the fix that makes the drag track the finger.
- **Switch-off** stays visible + safe-area-pinned, calls `commitPendingShred()`, then develops, then dismisses; on develop error it surfaces `lastError` and stays on the table.
- **Shutter must stay async + serial:** pocket writes off the main actor on the `PocketWriter` actor, serialized (the journal write is a read-modify-write — concurrent writes drop a rapid-fire capture). FAIL-CLOSED intact (only the obscured render is stored; the encrypted original is scratch).
- **Reopen:** keep `.id(lightTableOpenCount)` minting a fresh surface per open.
- **Shred persistence:** `commitPendingShred()` wired to switch-off, scenePhase-background, develop, new-shred. 4s undo window intact.
- **Screen-width pin + dead-centre + safe-area-respect** (device-only fixes) must stay.
- **Film look:** continuous transparent perforations + black gutter; the parent must NOT paint an opaque black background behind the strip (it would turn the holes black).
- Keep the unit suite green; keep face-fix (inspect) working; Reduce-Motion fallbacks on every physics path.

## 8. Open follow-ups + tuning knobs

- **Awaiting Carl's build-355 feedback** on the strip mechanics (keep close, cut whole-shred, take-back insert, the reopen, the slower commits). Likely tuning round next.
- **Pinch-to-inspect may be flaky** now that the pan is `.highPriorityGesture` (double-tap still inspects reliably). Watch for Carl flagging it.
- `wholePlateRender` uses `ImageRenderer` with `UIScreen.main.scale` (matches `ReviewView`); may deprecation-warn on newer SDKs — could thread `@Environment(\.displayScale)` later.
- Tuning knobs Carl will reach for: keep fly (0.46s) / next-slide (0.48s) / take-back insert (0.52s); shred lift/spread; perforation hole size (11x14) + pitch (22pt); gutter width (6pt); warm-up (~0.48s); drag commit thresholds (60pt) / `verdictTravel` (220pt).
- Still-open code-review items on PR #195 (fix before the staging->main promotion gate): `try?`-swallowed store errors; face-fix lost if an undo-window shred fires during inspect; main-thread decrypt on inspect-open; recognised-person names not persisted (inspect captions blank — needs `FaceRecord.name`); retire the dead in-memory `ReviewQueue` double-write.
- Remaining from the original 11-item stack that have NOT been separately built: the **open/close choreography for the whole TABLE** (two-beat open: light, then negatives roll in from the right; three-beat close: pluck prints L->R, strip peels back, dissolve to viewfinder) and the **clothesline-as-fit-to-width-scrubber + floating preview** (reuse `ScrubberLayout` from `ReviewView`). Confirm with Carl whether these are still wanted after the current mechanics settle.

## 9. Gotchas (saved as memories)

- [[gotcha_swiftui_drag_starved_by_child_gestures]] — a parent `DragGesture` frozen during the drag (only `onEnded` fires) is starved by descendant pinch/double-tap; fix `.highPriorityGesture`. And the sim's synthetic swipe can't verify drag-tracking.
- [[gotcha_lighttable_sim_visual_repro]] — the app fatal-errors on the sim (no camera); the three temp hacks to eyeball a layout; revert before commit.
- [[gotcha_xcodegen_generate_before_device_build]] — run `xcodegen generate` before every device build (.xcodeproj is generated).
- [[feedback_report_build_number_on_push]] — report the build number every device install.
- [[project_myclick_protocol_repo]] — crypto/data-flow changes go in the public `myclick-protocol` `PROTOCOL.md`; decisions as ADRs in `myClick/docs/adr`.

## 10. Artifacts

- Branch/PR: `feat/light-table-static` / [PR #195](https://github.com/carlheinmostert/myClick/pull/195) (UNMERGED; build 355 = HEAD `097e141`, pushed).
- Issue: #153 (source of truth for the UX design + its evolution).
- ADR-0006 (on-device encrypted store lanes); normative crypto in `myclick-protocol` `PROTOCOL.md` §8.8-8.9.
- Prior handoff (superseded by this one): `docs/HANDOFF_2026-06-09_light-table-clothesline.md`.
- Mockup: `docs/mockups/light-table-mockup.html`.
