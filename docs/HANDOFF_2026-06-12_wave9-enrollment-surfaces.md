# Handoff — Wave 9: enrollment-surface fixes (teach flow, compass pose grid, review-grid order) — 2026-06-12

> For the next fresh session. **Carl has LOCKED the wave-9 brief (items 52/53/54 below) but has NOT yet said "execute wave" — your first move is to confirm he's ready (or he may say it in his opening message), then run the wave pipeline in the background.** He has granted standing autonomy for this work-stream: build whole batches without per-item asks, deploy when gates are green, WhatsApp the build number. Work in YOUR OWN worktree; never touch the shared main checkout.

## Table of contents

1. [Where things stand](#1-where-things-stand)
2. [The wave-9 brief (locked specs)](#2-the-wave-9-brief-locked-specs)
3. [Code starting points](#3-code-starting-points)
4. [The wave pipeline + rig laws](#4-the-wave-pipeline--rig-laws)
5. [Working agreement with Carl](#5-working-agreement-with-carl)
6. [Deploy recipe](#6-deploy-recipe)
7. [Environment gotchas](#7-environment-gotchas)
8. [Artifacts](#8-artifacts)

## 1. Where things stand

Branch **`lt-355plus`** in worktree `/Users/chm/dev/myClick/.claude/worktrees/sleepy-lewin-1c32d9`, tip **`481976a`** (wave 8 + two staging merges: enrollment b2 PRs #230/#219 + perf PR #232), pushed to `origin/feat/light-table-static` = [PR #195](https://github.com/carlheinmostert/myClick/pull/195) (unmerged, -> staging). Suite **635/0** (iPhone 17 Pro sim, 11-test Vision/CoreML quarantine). **Build 412 is on Carl's iPhone CHM and device-verified** (loupe true-glass JSON checked on-device).

The canonical feedback stack lives in ONE edited-in-place comment: <https://github.com/carlheinmostert/myClick/issues/153#issuecomment-4680329855>. Read it first — it is the source of truth for verdicts and numbering (next free number: 56). Status: items 1–18, 21–27, 29–41, 48–51 all device-PASSED; 28 withdrawn; 42/43/44/46/47 parked behind item 52; standing passes 19/20 still owed by Carl (not blockers).

Both Light Table waves AND the enrollment stream now ship through this session's pipeline. Lesson that shaped this brief: **two enrollment surfaces shipped dead on device** (no device verification in their original session) — wave 9's purpose is to fix them at the Light-Table standard of proof.

## 2. The wave-9 brief (locked specs)

Carl-confirmed 2026-06-12 (incl. a mockup he approved — see section 8). Verbatim spec table also in the #153 comment.

- **Item 52 — teach flow dead.** Tapping a blurred face in the post-capture review must open the **"Who is this?" dialog** (existing roster members only — never "add new person"); picking a name un-blurs the face AND teaches the member's profile (quality-gated; honest "too blurry" note when it can't); "Show anyway" reveals without teaching. ON DEVICE the dialog never appears — the tap falls through to the OLD reveal-toggle. Suspect family: tap captured by an earlier gesture (same family as the undo-button and detected-face bugs this stream fixed — see memories). Fix + REAL-TAP rig on a seeded blurred face. When fixed, restore test cases 42/43/44/46/47 to the stack.
- **Item 53 — person card becomes the compass pose grid** (absorbs item 45; mockup approved). Header: name + counts line. **Look-switcher chips**: selected look + other looks + a dashed **"Add a look"** chip — this is a NEW entry point; Carl: "I don't have any way to register different looks at this point", so the journey to enroll an additional look/variant for an existing person must exist end-to-end. Below: the **compass grid** — fixed 3x3, **Front dead-centre**, each pose tile in its geometric position around the face (up-left top-left, etc.), WELL-SIZED photos (the current small geometrically-spaced icons are explicitly rejected). **The compass never re-flows**: irrelevant/uncaptured poses render greyed in their correct slots. **One tap on a pose = straight into single-pose recapture**; the new picture lands back in its slot. Contested cells keep the #219 stacked peek inside the grid. Chips switch the whole grid to that look.
- **Item 55 — shutter feedback lags the finger (added after this doc was first written).** Rapid shooting: after Carl stops pressing, the camera keeps audibly/haptically "going off". The shutter's audible + tactile feedback must fire SYNCHRONOUSLY with the capture moment (the press); the parallel async processing pipeline (#232) may take its time silently. Suspect: feedback fired from pipeline completion (the queue draining late) rather than at capture. Region: the capture path in `ViewfinderModel`/`CameraSession` + wherever the shutter sound/haptic is triggered. Fold into wave 9 as its own lane.
- **Item 54 — after-recapture review grid: same compass law.** The grid shown after a recapture session adopts the identical fixed compass ordering (Front centre). Today Front sits top-left and the rest are shuffled. One shared layout law for both surfaces — extract it as pure math (existing pattern: namespaces in `LightTableLayout.swift`; for enrolment surfaces pick the analogous home, e.g. a layout namespace near `PersonCardModel`).

Also open, not wave-9: [#220](https://github.com/carlheinmostert/myClick/issues/220) (Jetsam memory, Triage), standing passes 19/20 (Carl's).

## 3. Code starting points

All paths relative to the repo, on `lt-355plus`:

- **Item 52:** `ios/MyClick/Review/ReviewView.swift` ~line 433+ — the "Who is this?" `confirmationDialog` (gated on `whoIsThisFaceId`), `identify(faceId:asPersonID:)`, `queue.identify(...)` outcomes (`.taughtAndUnblurred/.noop/.unblurredOnly`). The dialog/quality-gate/refusal copy all EXIST and are unit-tested — the bug is that a tap on a blurred face never sets `whoIsThisFaceId` (falls into the old `queue.toggleFace(idx)` path). Look at the face-tap gesture wiring in ReviewView/`ZoomableImageView` and what changed around them in PRs #230/#232 (the review pill/light-box redesign touched `ViewfinderView`/`ReviewQueue`).
- **Item 53:** `ios/MyClick/Roster/` — `PersonDetailView` (current card: chips row `SetChipRow` shipped in #219 but Carl sees NO labels at all — first establish why it doesn't render: single-look hide? data? broken view), `PersonCardModel` (breakdown counts), `RosterStore.appendCorrection` / `removeCapture`. Single-pose recapture exists: `EnrolmentModel.scopeRecapture` + `recapture(pose)` (no-op under the mid-harvest guard — keep the graceful-decline). "Add a look" likely drives the existing variant machinery (sets like Bare/reading-glasses come from the enrolment sweep — find how a variant set is created and surface it from the card).
- **Item 54:** the post-recapture review grid in the enrolment flow (in-session review surface; #219 extracted `SetChipRow` from it). Find its grid ordering and replace with the shared compass law.
- **Pose set:** discover the actual pose enum (sweep poses) before drawing the compass; the layout is FIXED 3x3 regardless — grey what doesn't apply.

## 4. The wave pipeline + rig laws

Process per batch (proven over waves 4–8): **lanes in isolated worktrees (opus) -> integrator in the session worktree -> two adversarial reviews (intent + regression/edge/RM) -> fixer on blocker/major -> PARALLEL rigs (each creates its OWN fresh iPhone 17 Pro sim) -> device deploy with on-device diagnostic sanity -> WhatsApp.** Run it as a background Workflow; reuse the wave-8 script as the template (path in section 8) — it carries the full HARD CONSTRAINTS block (the sacred device-PASSED list). Update the constraints for wave 9: everything Carl passed on build 412 (items 31/32/33/34, 35–41, 48–51) is sacred; the #219 contested-cell semantics and never-mint guarantee are sacred; protocol §4.7/§14 wording in doc comments stays.

**Rig laws (memories: `feedback_rig_device_truth_laws`):** iPhone 17 Pro sims only; >1 scenario = parallel sims; REAL synthesized touches for any button/tap verdict (idb taps proven; direct method calls shipped a dead button once); device-shaped seeds (`DeviceShapedImage`); continuous gestures via the tick-driver pattern over a real `EncryptedPocketStore`; when a rig adopts a NEW tool, add it to the permissions allowlist in the same wave. For item 52 the rig MUST real-tap a seeded blurred face and see the dialog; for 53, real-tap a pose tile into recapture and verify the chip row renders for single-look AND multi-look people; for 54, frame-grab the grid and assert compass positions.

**Workflow mechanics:** runs die with network/Mac-sleep — arm `caffeinate -dims` (background) at wave start; on failure resume with `Workflow({scriptPath, resumeFromRunId})` (completed agents return cached). Lanes must `git fetch <session-worktree> lt-355plus && git reset --hard <base-sha>` (verify the tip — pass a literal short SHA, never prose like "merge=6"; wave-8 lanes hit that ambiguity).

## 5. Working agreement with Carl

- **Wave-round discipline** (memory `feedback_wave_round_discipline`): while Carl is testing/giving feedback, ONLY stack/reflect/answer — no agents, no builds, no deploys, not even for a crash. The wave runs ONLY on his explicit go ("Execute wave"). Then everything heavy runs in background sub-agents.
- **Stack tables** (memories `feedback_flick_stack_back_as_table`, `feedback_human_test_instructions`): every stack change -> flick the FULL stack back as a markdown table in the same reply; every row carries its item number (numbers never travel alone — he doesn't memorise the mapping); test instructions are step-by-step recipes in plain language (where to go, what to tap, what PASS looks like — no jargon like "two-up"/"provenance"; he called this out). Canonical record = the #153 comment, edited in place (`gh issue comment 153 --edit-last`).
- **Build numbers** (memory `feedback_report_build_number_on_push`): stamp via `sh ios/scripts/generate-build-info.sh` (= git commit count; BuildInfo.swift/BuildNumber.xcconfig are NEVER committed — `git checkout --` them before every commit), tell Carl the number, WhatsApp it: `curl -s "https://api.callmebot.com/whatsapp.php?phone=27828219102&text=<urlencoded>&apikey=6481513"`.
- Plain-English explanations; he's a visual learner — mockups/diagrams BEFORE design decisions (the wave-53 mockup pattern worked: he approved it in one round). No emojis. No colour-coding (one accent or none). Design corrections override prior implementations.
- Unattended runs: phone plugged in + UNLOCKED (Auto-Lock Never) for device steps; if locked, install-only and report honestly. Off-network is fine — devicectl tunnels over USB.

## 6. Deploy recipe

From the session worktree (`sleepy-lewin-1c32d9`), tip = final wave commit:

```bash
git checkout -- ios/MyClick/BuildInfo.swift ios/MyClick/BuildNumber.xcconfig
sh ios/scripts/generate-build-info.sh        # note the number
cd ios && xcodegen generate
xcodebuild -scheme MyClick -destination 'generic/platform=iOS' -derivedDataPath /tmp/lt-device -allowProvisioningUpdates build
UDID=6674E9EC-4824-575C-B891-6366AA311FB7
xcrun devicectl device process terminate --device "$UDID" camera.myclick.ios
xcrun devicectl device install app --device "$UDID" /tmp/lt-device/Build/Products/Debug-iphoneos/MyClick.app
xcrun devicectl device process launch --terminate-existing --device "$UDID" camera.myclick.ios
```

Diagnostic launches: `... launch ... camera.myclick.ios -- -LoupeDiagnostic` (the `--` separator is required for leading-dash args). The on-device loupe geometry JSON lands in the app's Documents; pull via `devicectl device copy` and delete stale local copies before reading (`capturedAt` must match the launch). After the deploy, push `lt-355plus:feat/light-table-static` so PR #195 tracks.

## 7. Environment gotchas

- **Permissions allowlist is UNTRACKED**: `.claude/settings.json` (full wave toolchain incl. xcodebuild/xcrun/idb/ffmpeg/git/gh/python3 wildcards + sim MCP tools) exists in the main checkout `/Users/chm/dev/myClick/.claude/settings.json` and in the wizardly-zhukovsky worktree — **copy it into your own fresh worktree** or Carl gets approval pop-ups again (he has complained twice; this matters to him).
- Sim suites: `CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY="-" CODE_SIGN_ENTITLEMENTS=<ABSOLUTE PATH>/ios/CI/Tests.entitlements` (relative path breaks the RecognitionKit subproject); 11-test Vision/CoreML quarantine is encoded in `ios/MyClick.xctestplan`. `EnrolmentModelTests` flakes under full-suite parallel load on the local sim (AVCaptureSession infra, a DIFFERENT test each time) — green in isolation = environmental, say so.
- `xcodegen generate` before every build (`.xcodeproj` is git-ignored/generated). Light Table fatal-asserts on camera-less sims — rigs use runtime launch-arg gating (existing harnesses: `-LoupeDiagnostic`, `-LoupeShapeRepro`, `-LoupeChromeRepro`, `-LightTableCarryRig`, `InspectHandleDragRig`; SimRig.active pattern).
- Memories to read before touching gestures/geometry: `gotcha_swiftui_drag_starved_by_child_gestures`, `gotcha_swiftui_fresh_mount_in_animated_transaction`, `feedback_rig_device_truth_laws`, `project_simrig_recipe_v2`.

## 8. Artifacts

- **Canonical stack/verdicts:** the #153 comment (link in section 1). **Issue #153** = Light Table UX source of truth.
- **Wave-8 workflow script (the template — full constraints block, lane/review/rig/deploy prompt shapes):** `/Users/chm/.claude/projects/-Users-chm-dev-myClick--claude-worktrees-wizardly-zhukovsky-e96f9c/7517a790-8bc5-4aba-a264-ee4767b7728e/workflows/scripts/lighttable-wave-8-wf_4edf1d9e-032.js`
- **Approved item-53 mockup:** rendered in the prior session (widget `person_card_pose_compass_mockup`); the spec prose in section 2 + the #153 comment captures everything it showed (chips row incl. dashed "Add a look"; fixed 3x3 compass, Front centre emphasised; greyed slots; per-tile camera affordance; caption "tap any pose to recapture just that one").
- **Enrollment PRs for context:** [#230](https://github.com/carlheinmostert/myClick/pull/230) (subject-only blur + sidecars), [#219](https://github.com/carlheinmostert/myClick/pull/219) (contested cells — read its body for the two-seat budget + card semantics), [#232](https://github.com/carlheinmostert/myClick/pull/232) (perf + light-box button).
- **Prior handoff (waves 4–8 deep history):** `docs/HANDOFF_2026-06-11_light-table-feel-waves.md` — superseded by this one for the active brief, still the best record of the Light Table mechanics and their sacred behaviours.
- Open watches: [#220](https://github.com/carlheinmostert/myClick/issues/220) Jetsam memory (Triage); [#212](https://github.com/carlheinmostert/myClick/issues/212) keep-path fly-in (dormant, Carl passed item 10).

**Suggested skills for the next session:** none required at start (the pipeline is plain Workflow orchestration); `anthropic-skills:send-whatsapp` for deploy notifications (direct curl also works — section 5); `manage-issues-intake` for parking tangents; `handoff` again at that session's close.
