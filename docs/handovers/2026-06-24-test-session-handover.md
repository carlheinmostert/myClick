# Test-session handover — validate the 2026-06-23/24 build wave

> For a FRESH session whose sole job is to **deploy the dev app, build a device test list, and then stack Carl's feedback**. Everything below was built this wave and is on `staging` (device-unverified) or on the `feat/dev-flavour-deeplinks` branch. Do not re-derive context — references are linked.

## Table of contents

1. [Your mission](#your-mission)
2. [Step 1 — deploy the dev app](#step-1--deploy-the-dev-app)
3. [Step 2 — build the test list](#step-2--build-the-test-list)
4. [Step 3 — stack feedback (wave-round discipline)](#step-3--stack-feedback-wave-round-discipline)
5. [State + references](#state--references)
6. [Rails and gotchas](#rails-and-gotchas)

---

## Your mission

1. **Deploy** the dev flavour (build 780) to Carl's iPhone.
2. **Build the test list** below into a numbered, device-runnable checklist and give it to Carl.
3. **Stack his feedback** as he tests — strictly per the wave-round discipline (§3). Do NOT fix, build, or deploy mid-round; only stack/reflect/answer until he says the round is done.

## Step 1 — deploy the dev app

The build is the **DEV flavour** (`camera.myclick.ios.dev`, scheme `myclickdev://`, **staging** Supabase backend, home-screen name "myClick dev", dev tools on) from branch **`feat/dev-flavour-deeplinks`** — i.e. current `staging` PLUS this wave's deep-link/flavour isolation. It is a USB device install (NOT TestFlight — TestFlight comes later).

- **Build 780 is already compiled + signed** at `/Users/chm/dev/myClick/.claude/worktrees/dev-flavour/ios/DerivedData/Build/Products/Debug-iphoneos/MyClick.app`. If that worktree/DerivedData is gone, rebuild: `cd <worktree>/ios && xcodegen generate && xcodebuild build -scheme MyClick -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath ./DerivedData -allowProvisioningUpdates` (Debug config = the .dev flavour). Recreate the worktree off `origin/feat/dev-flavour-deeplinks` if needed.
- **Install:** `xcrun devicectl device install app --device 6674E9EC-4824-575C-B891-6366AA311FB7 <MyClick.app>` then launch `camera.myclick.ios.dev`. (iPhone CHM. It showed **"unavailable"** at handover time — Carl must plug in via USB-C + unlock + Trust; wait for `available` in `xcrun devicectl list devices`.)
- **Report the build number (780)** to Carl per the standing rule; the viewfinder shows it bottom-right.
- **Sign-in prereq:** the dev build's magic-link callback is now `myclickdev://login-callback`. Carl is adding that to the staging Supabase redirect URLs (`gjwsgizrruxhviuffhqj` → Auth → URL Configuration). An existing session carries over the reinstall (same `.dev` keychain); only a fresh sign-out/in needs the redirect. See [[project_testflight_process]].

## Step 2 — build the test list

Turn the following into a numbered, scoped device checklist. Two groups.

### A. This wave's unvalidated deliverables (all on `staging`, never device-tested except early Mode B build 734)

- **Mode B import (Plan 1)** — empty Light Table → "Import photos" (camera roll / Files) → recognised people kept, strangers obscured → develop. Recognition context = the camera's own rule (importer's active Clicks ∩ premises), presence-gated, fail-closed. ([#372](https://github.com/carlheinmostert/myClick/pull/372))
- **Mode B import-progress** — during import the UI stays responsive, photos trickle onto the Light Table one-by-one, and an "Importing N of M…" spinner shows. ([#402](https://github.com/carlheinmostert/myClick/pull/402))
- **Mode B provenance (Plan 2)** — develop a photo → Settings → Developer → Provenance report → read the stamp (mode / Click / kept+obscured counts / time); then in Photos "Export Unmodified Original" and re-read via the report → the stamp survives. Identity-free, in-file (EXIF+XMP). ([#414](https://github.com/carlheinmostert/myClick/pull/414))
- **Slice 5 — Premises UI** — Click detail (admin, non-family) → "Places" → add a place (address search recentres + draw the polygon), save; add an event (start/end window read-only + Extend); delete the last premises → the unrestricted "recognises everywhere" confirmation. Device-truth items: drag-to-refine vertices, live-location centring, landscape. ([#426](https://github.com/carlheinmostert/myClick/pull/426))
- **Dev-flavour deep-link isolation (the reason for this dev build)** — tap a `myclick://join?code=…` invite (prod scheme) → it must open the PRODUCTION app, NOT dev; a `myclickdev://join?…` invite opens dev; the dev app reads "myClick dev" and is on the staging backend. (branch `feat/dev-flavour-deeplinks`, unmerged)

### B. "To test" items on the Issues board (cross-checked this session — 10 are on `staging`)

Each fix is on `staging`; verify on device: **#396** (family-Click creation not blocked by a stale home-Click id), **#329** (always-visible Light Table toolbar icon + count + last-photo thumbnail), **#339** (same child / co-guardian request-accept consent flow), **#153** (Mode B undo+power in one top band), **#128** (build number auto-derived from git), **#167** (landscape photo saved landscape + obscuring aligned), **#325** (decryptFailed in-card Retry), **#320** (active Clicks from server `list_my_clicks`), **#299** (camera-input failure → permission message + Open Settings), **#225** (roster delete fails loud).

**FLAG to Carl:** board items **#100** (tactile feedback on camera/flip buttons) and **#102** (discoverable camera-diagnostic control) are in the "To test" lane but have **no fix on `staging`** — either mislabeled or never built. Confirm done/undone or move them out of To-test; do not list them as testable.

## Step 3 — stack feedback (wave-round discipline)

As Carl tests, follow the established discipline exactly (these are standing rules — see the memory index):

- During a feedback round, **only stack / reflect / answer.** No sub-agents, no builds, no deploys — **not even for a crash** — until Carl explicitly signals the round is done. Then the whole wave runs in background sub-agents. [[feedback_wave_round_discipline]]
- **Every time the stack changes, reflect the FULL stack back as a markdown table** in the same reply. [[feedback_flick_stack_back_as_table]]
- **Engage his metaphor-rich design/feel feedback earnestly** — never trivialise it. [[feedback_take_comments_seriously]]
- A distinct, scope-expanding item that isn't part of the current task → **park it as a GitHub issue** via the `manage-issues-intake` skill (rich body, bare in TRIAGE, on Project #4), announce in one line, continue. [[feedback_new_issues_must_land_on_project_board]]

## State + references

- **`staging` tip** carries the whole wave; `main` does NOT yet (a `staging→main` privacy-gate review was started this session and is owed before promotion). Mode B Plan 3 (share extension) is backlogged ([#415](https://github.com/carlheinmostert/myClick/issues/415)); premises event-window authoring ([#427](https://github.com/carlheinmostert/myClick/issues/427)); Slice 7 billing deferred (backend ready, dormant).
- **Specs/plans/ADRs on `main`** (Document Library, `docs/library/index.html`): Mode B school-import + provenance + premises designs and plans; ADR-0014 (unified provenance).
- **Resume memories:** [[project_mode_b_plan1_merged_2026_06_22]] (the Mode B + provenance + Slice 5 state), [[project_testflight_process]] (dev/prod TestFlight lines + creds + the dev-flavour isolation).
- The `feat/dev-flavour-deeplinks` branch is **unmerged** (held until the Supabase redirect lands so dev sign-in doesn't break); after QA it merges to `staging` with a review.

## Rails and gotchas

- **Device-truth laws** [[feedback_rig_device_truth_laws]]: real device for camera/recognition/crypto; the sim can't verify drags (synthetic swipe = no intermediate moves) or live location.
- `xcodegen generate` before any device build [[gotcha_xcodegen_generate_before_device_build]]; never hand-edit `BuildInfo.swift` (auto-stamped).
- **Do NOT merge to `main`, push a production TestFlight, or apply prod schema** — those are Carl's gated calls.
- Two-user / cross-account reset is fiddly — staging TRUNCATE + `.dev` uninstall/reinstall, not just sign-out. [[gotcha_dev_rig_staging_reset_key_provisioning]]
- The dev app is **camera.myclick.ios.dev on the staging backend** — separate keychain/data from the prod app; don't confuse the two on the home screen ("myClick dev" vs "myClick").

**Suggested skills for the next session:** none for the testing itself; use `manage-issues-intake` to park scope-expanding feedback. The feedback-stacking is the wave discipline above, not a skill.
