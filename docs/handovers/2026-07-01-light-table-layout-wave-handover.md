# Handover — Light Table layout wave + device-feedback build (2026-07-01)

*This session picked up from the two earlier 2026-07-01 handovers (the overnight merge wave and the device-feedback build wave). It triggered the device-feedback build (F5-F19 + landscape C, build 1102), confirmed a Release/TestFlight build-blocker (issue #557), locked the Light Table layout spec into the Library, then implemented that layout and shipped it to Carl's phone as build 1104. Nothing was merged to staging or main beyond documents; the code sits on unmerged branches awaiting Carl's device verification.*

## Table of contents

1. [TL;DR](#tldr)
2. [Device-feedback build wave (F5-F19 + C)](#device-feedback-build-wave-f5-f19--c)
3. [Build-blocker: issue #557 (RingNavShell in Release)](#build-blocker-issue-557-ringnavshell-in-release)
4. [Light Table layout: spec locked + implemented](#light-table-layout-spec-locked--implemented)
5. [What is on Carl's phone](#what-is-on-carls-phone)
6. [Branches and where things live](#branches-and-where-things-live)
7. [Open items and next steps](#open-items-and-next-steps)
8. [Gotchas learned this session](#gotchas-learned-this-session)
9. [References](#references)

## TL;DR

- The device-feedback build wave shipped as build 1102 on the branch `integ/feedback-build-2` (thirteen fixes F5-F19 plus the landscape fix C). Unmerged; held for Carl's device verification.
- A real Release/TestFlight build-blocker was confirmed and filed as issue #557: the default camera UI `RingNavShell` is fenced to `#if DEBUG` but referenced unconditionally, so a Release build fails to compile. It is masked because all recent testing is the Debug `.dev` build. Must be fixed before the next TestFlight.
- The Light Table layout was locked into a spec doc in the Library, then implemented and shipped to Carl's phone as build 1104 on `feat/light-table-layout-ratios`. Unmerged.

## Device-feedback build wave (F5-F19 + C)

Triggered from `docs/handovers/2026-07-01-device-feedback-build-handover.md`. A workflow implemented the ready fixes on one integration branch, built the `.dev` flavor, and installed it to Carl's iPhone CHM as build 1102.

- In the build: F5 (publish gap/clip), F6 (Done-to-root + auto-focus on create/enrol), F7 (remove debug HUD), F8 (frosted text grey, no chip, global), F9 (hub names render), F10 (streaming opt-in checklist + "Stream" label), F11 (matrix-waterfall Stream glyph), F12 (no signed-out card flash), F14 (wider camera-side handles), F15 (three depth dots not four), F16 (remove the power/off button), F18 (dark-frost streaming section), F19 (portrait-lock Stream + Light Table), plus C (landscape camera fix).
- Excluded: F17 (Mode B import posture, awaiting Carl's A/B/C decision) and W9 (photographer request/approve, needs a second device). F13 was dropped. F1 (full-screen heart safe-area) was already merged.
- Structure: `integ/feedback-build-2` was built by rebasing the landscape fix onto `origin/staging`, then merging seven file-disjoint fix-group branches. Compiled first try, all merges clean.

Status: unmerged. Held for device verification. The eventual merge to staging also carries the three staging migrations (0058, 0059, 0060) named in the original device-feedback build handover.

## Build-blocker: issue #557 (RingNavShell in Release)

Investigated on request and confirmed by running a Release compile.

- `ios/MyClick/RingNavShell.swift` is entirely inside `#if DEBUG` (opens line 1, closes line 804; no `#else`), but `ios/MyClick/MyClickApp.swift:457` references `RingNavShell(...)` unconditionally in `mainScene`.
- Release strips `DEBUG` (Release sets `SWIFT_ACTIVE_COMPILATION_CONDITIONS = MYCLICK_DEVELOPER`, no `DEBUG`), so `fastlane beta` (Release off main) fails: "cannot find 'RingNavShell' in scope".
- Masked because all recent verification is the Debug `.dev` build. Introduced 2026-06-27 (commit 8cab069d, "ring is the default mount").
- Fix options: (A) quick unblock, change the fence to `#if MYCLICK_DEVELOPER` (set in both Debug and Release); (B) proper long-term, un-fence `RingNavShell` entirely and fence only genuinely dev-only pieces. Recommend A now to unblock TestFlight, track B.

Status: filed as issue #557 (on the project board, Stage = Triage, bare). Decision needed from Carl before any TestFlight promotion.

## Light Table layout: spec locked + implemented

Carl iterated on the Light Table layout via mockups, then locked it.

- The spec: five vertical bands as shares of screen height. No Man's Land 7 percent (top to just below the Dynamic Island), B1 2 percent (laser table to film strip top), film strip 51 percent (height preserved), b1 2 percent (equal to B1), Streams UI 38 percent (the rest). The governing rule is B1 = b1, which pulls the Streams UI up and closes the dead gap. Inside the Streams UI: header 16 percent (status text pinned to the top), then the streams animation and the click polls as two equal 50 percent halves of the space below the header. The laser table sits below the Dynamic Island; the tool pill floats and is excluded from the band math.
- Locked into the Library as `docs/light-table-layout-spec.md` plus the diagram `docs/mockups/light-table-layout-spec.html`, under the Product and UX group (main commit 5e58b2e2).
- Implemented on `feat/light-table-layout-ratios` (off `integ/feedback-build-2`). The first build's ratios drifted (the Streams panel rendered short and its internal split was off) because the band math was verified only in the abstract, and the simulator reports zero safe-area insets. The fix reworked the layout to anchor on measured geometry plus full glass height (honest on both device and simulator), and this time the rendered bands were measured on the simulator: 7.0 / 2.0 / 50.8 / 2.0 / 38.2 percent, header 16 percent, two equal 140pt halves, panel to the bottom glass edge with no dead gap. Shipped as build 1104.

Status: unmerged on `feat/light-table-layout-ratios` (@ b5794a14, build 1104). Awaiting Carl's device verification of the ratios.

## What is on Carl's phone

Build 1104 (`.dev` flavor, bundle `camera.myclick.ios.dev`, installs alongside prod) on iPhone CHM (iPhone 17 Pro). It carries the corrected Light Table layout on top of the device-feedback build wave.

## Branches and where things live

- `integ/feedback-build-2` @ 70cbb4cb (build 1102): the F5-F19 wave + landscape C, off staging. Unmerged.
- `feat/light-table-layout-ratios` @ b5794a14 (build 1104): the Light Table layout, off `integ/feedback-build-2`. Unmerged. This is what is on the phone.
- `main`: the Light Table layout spec + diagram (5e58b2e2); issue #557 filed.
- Merge chain when ready: `feat/light-table-layout-ratios` rides on `integ/feedback-build-2`, which merges to `staging` (bringing C + F5-F19). Nothing goes to main or prod without Carl.

## Open items and next steps

1. Carl verifies build 1104's Light Table ratios on device (Streams panel ~38 percent, header 16 percent, two equal filled halves, no bottom gap, equal gaps around the strip).
2. Merge the layout down: `feat/light-table-layout-ratios` then `integ/feedback-build-2` to staging (with the three staging migrations 0058-0060), once device-verified.
3. Decide the #557 fix (A quick vs B proper) before any TestFlight promotion.
4. Device-verify the rest of the F5-F19 wave (build 1102) and the landscape fix C.
5. F17 (Mode B import) still owes Carl's A/B/C decision; W9 needs a second device.

## Gotchas learned this session

- `timeout` is not installed on macOS by default; wrapping a device check in `timeout ...` silently no-ops (the command is not found and the real command never runs). Use the tool directly.
- Device-versus-simulator safe-area divergence (tracked as issue #153): the simulator harness reports zero safe-area insets, so layout math that adds `deviceSafeArea` renders short on the simulator and only looks right on device. Anchor layout on measured global geometry plus full glass height so it is honest on both platforms, and verify the rendered heights on the simulator, not just the math.
- Build-number stamp timing: the build number is the git commit count stamped at build time. Building before committing stamps the base count; commit the change first so the number bumps.
- SourceKit diagnostics in a worktree ("No such module 'UIKit'", "Cannot find type X in scope") are false positives from indexing without the iOS SDK; the real xcodebuild compiles cleanly.
- The CoreDevice id `6674E9EC-...` (used by `devicectl`) also resolves as the `xcodebuild -destination 'id=...'` when the device is available; earlier "destination not found" errors were the device being offline, not a wrong id.

## References

- Prior handovers: `docs/handovers/2026-07-01-overnight-merge-wave-handover.md`, `docs/handovers/2026-07-01-device-feedback-build-handover.md`
- Spec: `docs/light-table-layout-spec.md` (+ diagram `docs/mockups/light-table-layout-spec.html`)
- Issue: #557 (RingNavShell Release build-blocker)
- Branches: `integ/feedback-build-2` (1102), `feat/light-table-layout-ratios` (1104)
