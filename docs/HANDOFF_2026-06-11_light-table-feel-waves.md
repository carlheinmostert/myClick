# Handoff — Light Table feel-wave marathon (build 369 on device, wave 4 mid-build) — 2026-06-11

> For the next fresh session. **Build 369 (wave 3) is on Carl's iPhone; WAVE 4 was MID-BUILD when this session closed — your FIRST move is section 2 (harvest or confirm wave 4), your second is deploying its binary, your third is collecting Carl's numbered feedback against section 3.** Carl granted full autonomous coding authority for this work-stream ("finish all the coding decisions autonomously"); device installs are pre-approved over USB-C. Read the referenced artifacts instead of re-deriving them — every mechanism named here was adversarially verified and most were filmed on the simulator rig.

## Table of contents

1. [Where things stand](#1-where-things-stand)
2. [WAVE 4 IN FLIGHT — do this first](#2-wave-4-in-flight--do-this-first)
3. [Carl's dedicated test list (consolidated feedback)](#3-carls-dedicated-test-list-consolidated-feedback)
4. [Working agreement with Carl](#4-working-agreement-with-carl)
5. [The wave pipeline (the process that works)](#5-the-wave-pipeline-the-process-that-works)
6. [Deploy recipe](#6-deploy-recipe)
7. [Constraints — do not regress](#7-constraints--do-not-regress)
8. [Artifacts](#8-artifacts)
9. [Gotchas saved as memories](#9-gotchas-saved-as-memories)

## 1. Where things stand

Branch **`lt-355plus`** in worktree `/Users/chm/dev/myClick/.claude/worktrees/sleepy-lewin-1c32d9`, pushed to `origin/feat/light-table-static` = [PR #195](https://github.com/carlheinmostert/myClick/pull/195) (UNMERGED, -> staging). Tip at close: **`ad89a02`** (wave-3 squash) = **build 369, installed and launched on iPhone CHM**. Suite: **435 tests, 0 failures**.

One marathon day took the table from build 355 to 369 across four verified waves. What is IN build 369 and rig-proven (films in `/tmp/lt-wave3-rig/`, `/tmp/lt-batch-rig/`):

- **The laser-curtain cut**: 6 RED dots (2x size, idle glints, spark showers while feeding, no under-lines), geographic slicing (strips above the beam, intact below, progress = fed-through fraction), magic-reversible knit on pull-back, strip closes DURING the destruction (tearHealBoost), commit = release past the beam.
- **The fly-in artifacts are dead** — two generations: (a) unconditional matched-geometry sources (fixed structurally: `LineMatchID.flight/.parked`); (b) fresh window-mounts inside a live `withAnimation` (fixed: the cut's model swap runs in a `disablesAnimations` Transaction). Filmed byte-calm against Carl's own failing recordings.
- **Take-back**: streams continuously with the lift (gap opens/reverses with the finger), **splices where you are** (reel never repositions; finger drift steers the side), rise overlay lands pixel-aligned.
- **Persistent strip order**: `displayOrder` (Double, createdAt-space, midpoint splicing) end-to-end through the encrypted pocket journal; **filmed surviving kill-and-relaunch**. Spec home: `docs/data-model.md` section 9 (commit `966d06d` on main); PROTOCOL.md deliberately unchanged (its section-2 boundary excludes app-domain fields — reasoning recorded in the data-model section).
- **The room**: washing line is permanent furniture (dashed placeholder drop-target, white pegs), fit-to-width scrubber with floating preview, two-beat open / three-beat close (staging bugs remain — wave 4).
- **The loupe**: full-screen film-frame inspect with one-dial zoom (overscan + face-fix coordinate bugs remain — wave 4).
- **Cleanup + permanent tests gate** (Carl-ordered): 170 lines dead code removed (`5e57029`), 30+22 unit tests pinning every pure seam (`191d0a1` + wave-3 additions) — `LightTableLayout.swift` namespaces + `LightTableLayoutTests`.

## 2. WAVE 4 IN FLIGHT — do this first

Wave 4 (run `wf_fd753e53-8f9`, launched ~23:20) was building when the session closed. **Workflow runs DIE with their session and resumeFromRunId is same-session-only** — but lane work survives on disk. Items: Carl's 13/15/16/17/18/19/21 (section 3 D+E spells them out).

1. Check lane worktrees: `git worktree list | grep wf_fd753e53` → lane A (loupe round 3: screen-shaped frame, exit icon, black gutters, face-fix coordinates under zoom) and lane B (switch-on strip-invisible-then-thrown, switch-off strip-out-first-then-de-glow, the DEAD UNDO BUTTON — root-cause was suspected DryingLine lineDrag territory swallowing the capsule's taps). Last seen: lane A on item 17 (face-fix projection, the CRITICAL one), lane B state unknown.
2. For each lane: if it COMMITTED (git log in its worktree vs base `ad89a02`), harvest the SHA. If uncommitted-but-substantial, review the diff and either finish it in place or restart that lane fresh — judge by quality, not sunk cost.
3. Re-drive the remaining pipeline on the harvest (integrate -> 2 adversarial reviews -> fix -> rig). The full wave-4 brief with per-item specs, constraints, and the 6 rig scenarios (incl. the synthesized undo-button TAP test and the switch-off frame-ordering check) is in the saved workflow script: `/Users/chm/.claude/projects/-Users-chm-dev-myClick--claude-worktrees-sleepy-lewin-1c32d9-ios/01ef0be4-aac9-477c-9d7b-80ea4bbdfd36/workflows/scripts/lighttable-wave-4-wf_fd753e53-8f9.js` — reuse it verbatim (Workflow tool, scriptPath) if the lanes need a clean restart.
4. When green: deploy (section 6), WhatsApp Carl the build number (send-whatsapp skill; the CallMeBot API works via direct curl), and point him at section 3.

## 3. Carl's dedicated test list (consolidated feedback)

Carl replies by number. Items tagged **[w4]** are known-broken on 369 — only test on the wave-4 build.

**A. The cut**
1. Cut in a busy room (several photos, prints on the line, two cuts back-to-back): total stillness after each — no plate from any edge, no leftover film band.
2. Cut from the middle of a 6+ photo roll: same calm (this was the old artifact's exact trigger).
3. Tear feel: slices track the finger through the beam; pull back knits; flick-cut still shows the tear.
4. Lasers: bigger red dots, alive at idle; spark showers around the dots while feeding; no under-lines.

**B. Take-back and the line**
5. Splice-where-you-are: page anywhere, pull a print off the line — reel must NOT jump; print lands centre.
6. Splice steering: drift the finger left/right while lifting — splices on that side of centre.
7. Persistent order: splice, force-quit, reopen — order survives.
8. Scrub-to-fetch: scrub to float a preview, pivot upward — the previewed print lifts into take-back. Also scrub, release, then up-swipe the focused print.
9. Continuous open: gap opens millimetre-for-millimetre with the lift, reverses when lowered.

**C. Keep**
10. Keep with a deep roll (6+): watch for any plate darting in from a corner during a keep — the keep path deliberately kept its animated transaction to protect the fly ([#212](https://github.com/carlheinmostert/myClick/issues/212) watches this; a sighting decides its fate).

**D. The loupe** — all four [w4]
11. [w4] Film frame fitted to the screen — perforations fully visible top AND bottom (Carl screenshot of the 369 overscan is in the session record).
12. [w4] Exit icon top-right, works at any zoom; double-tap exits kept.
13. [w4] Opaque black film between photos while sliding — no transparent gaps to the room.
14. [w4] Face-fix under zoom: tapping an existing blur SELECTS it (never stacks a new one); the three control buttons respond. THE critical item — face-fix is the product's core promise.

**E. The room**
15. [w4] Switch-on: strip completely invisible through warm-up, then thrown in from the right with drama.
16. [w4] Switch-off: strip pulled off FIRST (exits right), THEN slow de-glow to the viewfinder.
17. [w4] Cut Undo button actually responds to the tap (it has NEVER worked — suspected gesture-territory swallow by the always-on line).
18. Warm-up length verdict (doubled in 366, no verdict yet).

**F. Standing regressions**
19. Develop to Photos + clean reopen; rapid captures land; paging unchanged.
20. One Reduce-Motion pass.

Items Carl has PASSED and must not regress: zoom-inside-static-frame (loupe item 14-of-366), the loupe-slide mechanic, the pull-away knit ("Portway Roy mode" in his voice notes = pull-away), keep-to-line feel, scrubbing feel.

## 4. Working agreement with Carl

- **Stack -> reflect -> go.** He numbers feedback against the test list, often via voice (transcription quirks: "watermark"/"clock line" = washing line, "Portway Roy" = pull-away). Reflect each item back before building. Tonight he granted standing autonomy: build whole batches without per-item asks, deploy when gates are green, WhatsApp the build number.
- **Never ship on green tests alone** — the rig films choreography and the films are the gate. His artifact reports were REAL every single time, even when three earlier "fixes" claimed victory; treat "still the same" as a fact about the code, not his eyes.
- **Design corrections override prior implementations** (e.g. splice-where-you-are replaced the home-slot return + far-jump pre-roll the same day they shipped). The metaphor is load-bearing: the film is physical; nothing moves except under the hand or settling from it; the camera feeds the reel; red is allowed ONLY because lasers are red ("we just indicated what it is we're describing").
- He is a visual learner — for status boards use the inline widget; for design explanations, plain-English story form, no file paths.

## 5. The wave pipeline (the process that works)

Per feedback batch: (optional root-cause phase with video forensics + rig repro sweep) -> 2-3 opus lanes in ISOLATED worktrees with tight briefs + the constraints block -> integrator merges semantically in the session worktree -> two adversarial reviews (intent + regression/edge/RM) -> fixer on blockers/majors -> RIG films scenario contracts -> deploy -> WhatsApp. Key learnings: lanes must verify their base commit (worktrees sometimes arrive on wrong branches); the integrator squashes to one commit; review minors get declined unless trivial+zero-risk; the rig needs the EXACT preconditions of any artifact (small stagings hide window-mount bugs — need >=5 frames, action >=3 from the edge). Network outages and Mac sleep kill workflows mid-run (caffeinate is armed during long runs; relaunch with the saved script + cached results).

## 6. Deploy recipe

USB-C works first-attempt (the "charge-only" note is dead — memory `project_usbc_deploy_works`). From the session worktree:

```bash
git checkout -- ios/MyClick/BuildInfo.swift ios/MyClick/BuildNumber.xcconfig   # NEVER commit these
sh ios/scripts/generate-build-info.sh        # build number = git rev-list --count HEAD
cd ios && xcodegen generate                  # .xcodeproj is generated/ignored
xcodebuild -scheme MyClick -destination 'generic/platform=iOS' -derivedDataPath /tmp/lt-device -allowProvisioningUpdates build
UDID=6674E9EC-4824-575C-B891-6366AA311FB7
xcrun devicectl device process terminate --device "$UDID" camera.myclick.ios
xcrun devicectl device install app --device "$UDID" /tmp/lt-device/Build/Products/Debug-iphoneos/MyClick.app   # retry loop ~6x
xcrun devicectl device process launch --terminate-existing --device "$UDID" camera.myclick.ios
```

If building while agents edit the worktree: build from the committed tip via `git worktree add --detach /tmp/lt-deploy-wt <sha>`. WhatsApp: `curl "https://api.callmebot.com/whatsapp.php?phone=27828219102&text=<urlencoded>&apikey=6481513"` (direct curl works; Chrome route unnecessary).

## 7. Constraints — do not regress

The sacred list (every wave's lanes/reviews/fixer carry it verbatim — copy from the wave-4 script, section 2 path above). Headlines: hand-driven law; one-sided direction-aware healShift; tearHealBoost pixel-equal close; animation-free cut model-swap; LineMatchID flight/parked; identity exits; resetInFlightGestures; .highPriorityGesture + full-width hit band (yields during inspect); undo FLOW logic (the BUTTON is wave 4's fix); commitPendingShred wiring; switch-off develop/error-restore; PocketWriter; .id(lightTableOpenCount); frosted backdrops (never opaque black); white pegs/ring; lasers red #E11D2A via `Color.chinagraph`; RM branch on every physics path; suite green (435+); BuildInfo/BuildNumber never committed; no emojis; named feel constants.

## 8. Artifacts

- PR: [#195](https://github.com/carlheinmostert/myClick/pull/195) (`feat/light-table-static` -> staging). Local branch `lt-355plus`, tip `ad89a02`.
- Issues filed tonight (boarded, Stage=Triage): [#211](https://github.com/carlheinmostert/myClick/issues/211) displayOrder rebalance; [#212](https://github.com/carlheinmostert/myClick/issues/212) keep-path fly-in watch.
- Docs: `docs/data-model.md` section 9 (displayOrder) — commit `966d06d` on main. Issue #153 = the UX source of truth. This handoff supersedes `docs/HANDOFF_2026-06-09_light-table-strip-mechanics.md`.
- Rig evidence: `/tmp/lt-wave3-rig/`, `/tmp/lt-batch-rig/`, `/tmp/lt-flyin-repro/` (before/after films), Carl's videos in `~/Downloads/ScreenRecording_06-10-2026*`.
- Saved wave scripts (reusable via Workflow scriptPath): under `.../workflows/scripts/` in the session dirs named in section 2.

## 9. Gotchas saved as memories

Read these before touching the strip: `gotcha_swiftui_fresh_mount_in_animated_transaction` (corner fly-ins), `gotcha_matched_geometry_sources_must_be_conditional` (.flight/.parked), `project_simrig_recipe_v2` (runtime gating — `#if targetEnvironment(simulator)` COMPILES OUT here; session-defaults pinning; seed through the store), `gotcha_swiftui_drag_starved_by_child_gestures`, `gotcha_xcodegen_generate_before_device_build`, `project_usbc_deploy_works`, `feedback_report_build_number_on_push`.

**Suggested skills for the next session:** none required at start (the wave pipeline is plain Workflow orchestration); `anthropic-skills:send-whatsapp` for deploy notifications; `manage-issues-intake` for parking tangents; `handoff` again at that session's close.
