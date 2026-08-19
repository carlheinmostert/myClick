# A-B Rig Orchestrator Runbook

## Table of Contents

1. [What this rig proves](#what-this-rig-proves)
2. [Prerequisites](#prerequisites)
3. [Per-run setup](#per-run-setup)
4. [Staging fixtures onto the sims](#staging-fixtures-onto-the-sims)
5. [Launching a sim as an account](#launching-a-sim-as-an-account)
6. [Executing each action](#executing-each-action)
7. [Reading and asserting a checkpoint](#reading-and-asserting-a-checkpoint)
8. [Run modes: unattended and interactive](#run-modes-unattended-and-interactive)
9. [Findings discipline](#findings-discipline)
10. [Device-truth carve-outs and the one open question](#device-truth-carve-outs-and-the-one-open-question)
11. [The report and the deep link](#the-report-and-the-deep-link)

---

## What this rig proves

There is **no compiled driver**. This document is the executable spec: the orchestrator
(Claude, working through the iOS-Simulator MCP tools) replaces Carl's hands on two
simulators, playing both sides of a cross-account conversation that would otherwise need
two iPhones and a human driving both. Two sims (`ab-rig-A`, `ab-rig-B`) run two dedicated
staging test accounts (Account A, Account B), and the choreography for each flow lives in
`sequences/*.json` (see `sequences/SCHEMA.md` for the file format) — recognition, Light
Table publish/shred, and re-key. Every step in this document maps one sequence-file
`action` onto concrete MCP calls; adding a step or a whole new flow means editing a
sequence file, never this runbook or a driver program.

The rig proves the **real app**: a real token-hash sign-in dismissing the real sign-in
gate, the real camera scene and Clicks Hub mounting afterward, real RPCs building the
world, and real on-device crypto (the simulator's runtime-gated software Secure Enclave
fallback) doing the recognition, sharing, and re-key work. See
[ADR-0053](../../../docs/adr/0053-sim-gated-ab-test-auth-and-on-device-world-build.md)
for the full design rationale of why the rig's launch path is shaped the way it is.

**The device-truth boundary.** A simulator has no camera and no hardware Secure Enclave.
Green-on-sim means the app logic, the RPC handshake, the sharing wiring, and the
recognition pipeline are intact — which is most of what actually breaks between builds —
and tells Carl a real-device run is worth doing and likely to pass. It is a **gate**, not
the final word. Anything that depends on a physical camera or hardware-attested key
material stays a permanent device-only sign-off (see
[Device-truth carve-outs](#device-truth-carve-outs-and-the-one-open-question)), and every
purely visual judgement (does the blur look natural, does the melt read correctly) is a
`check:"eye"` step in the sequence files, never asserted from the accessibility tree.

## Prerequisites

Before a run can start:

- **Environment variables**: `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` (staging, service
  role — never committed, sourced at run time only), `AB_ACCOUNT_A_EMAIL`,
  `AB_ACCOUNT_B_EMAIL`. These two emails are the single source of truth for which staging
  accounts the rig drives — they must be byte-identical to the emails migration 0100
  flagged `is_test_rig`. A mismatch does not fail quietly: `reset-world.mjs` calls
  `get_account_id_by_email` against these exact emails, and the reset RPC refuses any
  account it resolves to that isn't flagged, so a stale or misspelled env var surfaces as
  a named `is_test_rig` refusal, not a silent no-op.
- **Migration 0100 applied on staging** — the `account.is_test_rig` column plus the
  one-shot email backfill, and the canonical `reset_test_account_world(p_account_id uuid)`
  function (`SECURITY DEFINER`, `EXECUTE` granted to `service_role` only). Both rig
  accounts must have **signed in at least once** before 0100 was applied, because the
  backfill flags existing account rows by email — it cannot flag an account that doesn't
  exist yet.
- **A debug `MyClick.app`** — `cd ios && xcodegen generate` (the
  `.xcodeproj` is generated and git-ignored; a stale one fails with "cannot find type in
  scope") then `xcodebuild`, per the project's standard device-build convention. A
  simulator destination is the usual choice for this runbook, but it is a convenience,
  not a constraint: the rig also runs on a real device, which is where recognition scores
  and Secure-Enclave keys behave for real.

  **The gate is `#if DEBUG`, and nothing else.** This runbook previously said the sign-in
  path was "additionally gated at runtime on `DeviceEnvironment.isSimulator`". That
  condition was removed on 2026-07-27 (`9184de82`, implementing the 2026-07-26 amendment
  to ADR-0053) so the rig could run on device; the amendment updated the two call sites
  and left this sentence, and five source comments, describing a gate that no longer
  exists. Anyone auditing the boundary from that sentence would have concluded a runtime
  check protects it. It does not.

  What does contain it, per ADR-0053 §4, is two independent structural facts:

  1. **`DEBUG` is defined in no shipping configuration.** `ios/project.yml` sets
     `SWIFT_ACTIVE_COMPILATION_CONDITIONS` explicitly for each configuration: only `Debug`
     defines `DEBUG`. `ReleaseDev` (the beta_dev dev-TestFlight lane) and `Release` do not.
     So the rig is structurally absent from both TestFlight lanes and from the App Store
     artifact — the function, its caller and the launch-argument read all cease to exist.
  2. **A Debug build cannot reach production data at all.**
     `ios/MyClick/Backend/SupabaseConfig.swift:33` selects the deployment on
     `#if DEBUG || MYCLICK_STAGING`, so every Debug build points at the **staging**
     Supabase project. Even a Debug build on a real phone with a minted token hash signs
     into a staging account.

  A reviewer re-checks the first in one command from the repository root on
  `origin/staging` — every rig file must print `#if DEBUG`, and no `Release` or
  `ReleaseDev` line may contain `DEBUG`:

  ```
  head -1 ios/MyClick/Debug/ABRig/*.swift && grep -n 'SWIFT_ACTIVE_COMPILATION_CONDITIONS' ios/project.yml
  ```
- **Fixtures staged at their bench paths** — `ios/testbench/fixtures/roster.json`
  (containing a well-enrolled `lauren`) and `ios/testbench/input/IMG_1844.HEIC` (bench
  test case 5: `lauren` plus one stranger, already labelled in
  `ios/testbench/ground-truth/5.json`). Both are gitignored, Carl-supplied, real
  biometric material — see `FIXTURES.md` for exact provenance and reproduction steps.
  Neither is ever committed to the repo.

## Per-run setup

Run these once per boot session, and the `reset-world` + `validate-sequence` steps again
before **every** attempt, including retries of a run that failed partway:

1. `bash scripts/ab-rig/boot-two-sims.sh` — creates (first run) or boots `ab-rig-A` and
   `ab-rig-B` (device-truth law: iPhone 17 Pro), and writes their UDIDs to
   `scripts/ab-rig/.sims.env` as `AB_SIM_A_UDID` / `AB_SIM_B_UDID`. Idempotent — safe to
   re-run against already-booted sims.
2. `bash scripts/ab-rig/install.sh <path>/MyClick.app` — installs the debug app on both
   sims. Before installing, it runs `xcrun simctl bootstatus <udid> -b`, which blocks
   until each simulator has **finished** booting rather than merely started booting; skip
   this and an install (or the very first launch right after one) can hit a cold-sim
   crash on a simulator that is still spinning up its services. This pre-boot wait is why
   `install.sh`, not a bare `simctl install`, is the documented path.
3. `node scripts/ab-rig/reset-world.mjs` — resets **both** test accounts' Clicks,
   memberships, enrolments, and pockets to baseline via the `reset_test_account_world`
   RPC. Run this before every run, not just the first one: it baselines the
   **server-side** world, and doing so before every attempt also guards against a stale
   signed-in session left on a sim from a previous run silently answering for the wrong
   account on the next launch. It accepts optional `A`/`B` positional args to reset only
   one side; with no args it resets both.
4. `node scripts/ab-rig/validate-sequence.mjs sequences/<flow>.json` — schema-validates
   the sequence file you're about to run (`recognition.json`, `lighttable.json`, or
   `rekey.json`) before executing a single step of it. Exit 0 and an `OK` line means the
   file is safe to drive; a `FAIL` line means fix the sequence file first, never
   hand-wave around a validation error.

## Staging fixtures onto the sims

`scripts/ab-rig/stage-files.sh` is the only path onto a simulator's app container for
biometric material — nothing ships in the app bundle. Stage these once per fresh install
(the files live in the app's Documents container, which survives relaunches of the same
install; re-stage only after a reinstall or a simulator erase):

```bash
scripts/ab-rig/stage-files.sh push-roster  "$AB_SIM_A_UDID" ios/testbench/fixtures/roster.json
scripts/ab-rig/stage-files.sh push-fixture "$AB_SIM_B_UDID" ios/testbench/input/IMG_1844.HEIC
```

- `push-roster` writes to Sim A's `Documents/ab-rig/roster.json` — this is `lauren`'s
  enrolment **source**: the on-device world builder enrols `lauren` from this roster's
  own rich, pose-diverse captures (there is no separate single enrol portrait; an earlier
  design that used one was superseded). It requires the debug app already installed on
  Sim A, because it resolves the app's container via `xcrun simctl get_app_container` and
  fails loud if that container can't be found.
- `push-fixture` writes to Sim B's `Documents/ab-rig/fixtures/IMG_1844.HEIC` — the Mode-B
  import fixture `-ABImportFixture` feeds through the real importer.
- **The name must match.** The world builder enrols by case-insensitive name lookup
  against whatever roster was staged, and throws (fail-loud) if the requested name isn't
  present. The `-ABPersonName` launch argument must exactly name (case aside) an entry
  actually in the staged `roster.json` — today, `lauren`.
- **The third subcommand, `relay-handoff <A_udid> <B_udid>`,** does not run here — it runs
  mid-flow, after A's first admin `buildWorld` launch writes its invite. See
  [Launching a sim as an account](#launching-a-sim-as-an-account).

## Launching a sim as an account

Every launch mints a fresh token hash and passes it as a launch argument — there is no
interactive passkey ceremony on a sim.

**Actor A (admin):**

```bash
token=$(node scripts/ab-rig/mint-session.mjs "$AB_ACCOUNT_A_EMAIL")
```

`mint-session.mjs` writes the bare hashed token to stdout and all narration to stderr, so
`token=$(...)` captures exactly the value the app needs. Launch Sim A
(`control action:"launch"` on `AB_SIM_A_UDID`) with:

```
-ABTestAccount A -ABTestTokenHash <token> -ABBuildWorld -ABRole admin \
-ABClickName "AB Rig Click" -ABPersonName lauren -ABPeerEmail "$AB_ACCOUNT_B_EMAIL"
```

**Actor B (member):** the same shape, minted against `$AB_ACCOUNT_B_EMAIL`, with
`-ABTestAccount B -ABRole member -ABPeerEmail "$AB_ACCOUNT_A_EMAIL"` (no `-ABClickName` /
`-ABPersonName` — those are admin-only concerns). When the flow's very next action for B
is `importFixture`, add `-ABImportFixture <filename>` to that same launch — the filename
is resolved from the step's `args.fixture` (a bench test-case number, e.g. `5`) by looking
it up in `ios/testbench/testcases.json` to get the photo filename (`IMG_1844.HEIC`).
Importing is not a separate MCP action; it happens automatically during this launch (see
[Executing each action](#executing-each-action)).

**This launch-arg vocabulary deliberately does not end in `Rig`, `Repro`, or `Probe`, and
that is not an oversight.** `MyClickApp.debugRigActive` pattern-matches launch arguments
ending in those three suffixes and suppresses the real sign-in gate for every *other*
DEBUG rig in the codebase — those rigs are testing something downstream of sign-in and don't want it in the
way. This rig is the opposite: its entire point is to prove sign-in itself and the real
`mainScene` it falls through to. If a future launch flag is ever added to this vocabulary,
it must preserve this property, or the gate stops being exercised and the rig stops
proving anything real.

**The world build is a convergent relaunch loop, not a single pass.** `ABWorldBuilder` is
idempotent and re-run driven: A creates the Click, enrols `lauren`, and writes an invite
→ B joins (pending) → A admits B and distributes the current group key → B requests the
photographer role → A approves the outstanding capture request. Relaunch each sim with
`-ABBuildWorld` (A, B, A, B, A — five relaunches across both sims) until the world settles;
each `buildWorld` sequence step's `expect` names which pass it corresponds to. A settled
world is one where a subsequent relaunch's build pass is a clean no-op (nobody pending, no
outstanding capture request) — the sequence files' per-pass `expect` text is the checkpoint
to read against at each relaunch. **`relay-handoff <A_udid> <B_udid>`** must run after A's
**first** admin launch (which writes `Documents/ab-rig/handoff/invite.json` on Sim A) and
before B's **first** member launch (which reads that same file from its own container to
join) — B's world build fails loud with nothing to join if the handoff hasn't landed yet.

**Re-key: relaunch Sim A with `-ABRekey` (the sequences additionally pass
`-ABBuildWorld` as belt-and-braces).** The rekey action is not a UI control the
orchestrator taps — it is a dedicated admin build action. `runRekey()` lives inside
`ABWorldBuilder.run(_:accountID:)`, and it only runs when `config.rekey` is true; the call
site (`ABTestEntry.runPostProvision`) invokes `ABWorldBuilder` whenever `config.buildWorld`
**or** `config.rekey` is true, so `-ABRekey` on its own, without `-ABBuildWorld`, now runs
the builder and rotates the key — it is not a no-op. `rekey.json` still launches with both
flags present, since a settled world is the precondition the rekey assumes and re-running
`buildWorld` is a harmless, idempotent no-op once the world has already settled. Launch A
(admin) with both flags present:
`-ABTestAccount A -ABTestTokenHash <token> -ABBuildWorld -ABRekey -ABRole admin
-ABClickName "AB Rig Click"`. `runRekey()` resolves the *already-existing* shared Click by
its persisted stamp (it never creates one), finds the one active peer member, removes
them, and rotates the group key — idempotent, so a second rekey relaunch with no peer left
to remove is a clean no-op rather than an error. **The load-bearing automated gate is B's
`lighttable.marker.subject.<i>` label flipping from `lauren` to `stranger` on B's next
re-import** — there is no group-key-version accessibility hook in v1, so
`keyVersionAdvanced` and "key active on B" are `eye` / device-only sign-offs, read by
looking at the app (membership screen, any key-version readout it happens to surface),
never asserted from the tree.

## Executing each action

A per-action mapping from the sequence-file vocabulary to concrete MCP calls:

- **`signIn` / `buildWorld`** — both happen during launch; the launch arguments carry them
  and there is nothing further to do to trigger them. The checkpoint is: wait a few
  seconds for provisioning to complete, then read the tree
  (`ui_describe_all`/`read_page`, or the iOS-Simulator MCP's `control action:"screenshot"`
  + a tree read) to confirm the real camera scene mounted (for a fresh sign-in) or that
  the expected roster/membership state now holds (for a `buildWorld` pass).
- **`importFixture`** — arrives entirely via the `-ABImportFixture` launch argument;
  `ABFixtureImporter` decodes the staged file and feeds it through the real
  `ViewfinderModel.importImages` → `ModeBImporter` pipeline, the same collaborators a real
  shutter-press or user-driven Mode B import uses. There is no separate MCP action to fire
  the import itself — the checkpoint is that the Light Table opens with the develop on it;
  read `lt-band-status-chip` for its index/total counter.
- **`openLightTable`** — the review surface is the **Light Table** family
  (`LightTableInspectEditor`, the zoomed "loupe" reached by tapping a develop), never the
  retired `ReviewView`. Tap the centred develop on the strip to enter the loupe. This
  matters beyond terminology: the recognised-subject marker hook only exists on the loupe
  (`lighttable.marker.subject.<i>` was added specifically inside
  `LightTableInspectEditor`), so any step that later reads a marker needs an
  `openLightTable` step ahead of it — both `recognition.json` and `rekey.json` are written
  this way. Read `lt-band-status-chip` for index/total to confirm you're looking at the
  right develop.
- **`enableProvenance`** — **must precede any `readProvenance` step.** Flip the Provenance
  toggle in the floating toolbar (this drives `session.showProvenance`), which is what
  mounts the loupe's `lighttable.provenance.pill`. This step asserts nothing by itself —
  it exists purely to satisfy the ordering the next action depends on, and every sequence
  file that reads provenance already places it immediately before the first
  `readProvenance`. Do this every time regardless of which provenance identifier you plan
  to read next.
- **`readProvenance`** — read `lighttable.provenance.pill` (the loupe pill, gated by the
  toggle above) and/or `lt-band-provenance-label` (the control band shared by strip and
  loupe) for the string "Kept N Obscured N Removed N", and assert the parsed counts
  against `assert.provenance`.
- **`confirmRecognised`** — read `lighttable.marker.subject.<faceIndex>`; its
  accessibility **label** is the recognised person's name, or the literal string
  `"stranger"` for anyone not matched. This element is always present regardless of the
  separate Face-Markers stroke toggle — it was added specifically so the rig can read the
  recognised/stranger verdict off the tree without any face-marker UI state in the way.
  Assert the label against `assert.marker`.
- **`publishFlick` / `discardCut`** — **actuation, not observation.** Publish, keep, and
  discard are raw SwiftUI `DragGesture`s with **no** accessibility action at all — they
  cannot be tapped, only dragged, so every one of these steps is injected as a directional
  drag at coordinates (`control action:"swipe"` or `touch_path`), never `tap`.
  - **Which surface matters.** Keep and discard are decided **inside the loupe**
    (`LightTableInspectEditor`) at fit-zoom: a downward (south) drag past the commit
    threshold keeps and advances to the next develop; an upward (north) drag past the
    threshold discards/cuts. **Publish only fires from the strip** (`LightTableView`) — by
    design the loupe never mounts the publish rack at any zoom level, because opening the
    loupe is an editing posture, not a publishing one. Concretely: if the preceding step
    left you inside the loupe, close it (its top-right close chrome) to return to the
    strip **before** performing a publish flick. A downward drag performed while still
    inside the loupe does not publish — it fires the loupe's own keep-and-advance
    decision instead. This will not crash anything, but it will show up as a mismatched
    `onTableCount`/`pocketAbsent` assertion rather than the intended publish outcome, so
    treat a failed publish assertion as a cue to check which surface the drag actually
    landed on before assuming the app is broken.
  - **How to inject the drag.** Read the develop's frame from the accessibility tree,
    compute a start point well inside it — clear of every screen edge by more than 4pt,
    since a start within 4pt of an edge fires the OS edge gesture instead of a content
    drag (left = back, top = notification shade, bottom = home/app-switcher, right =
    Control Center) — and drag roughly 40-60% of the develop's height in the required
    direction: publish is a south flick (down, on the strip), keep is a swipe-down (down,
    in the loupe), discard is a swipe-up cut (up, in the loupe). Prefer `touch_path` with several
    intermediate waypoints over a bare two-point `swipe`: this exact gesture's own code
    comments flag that a synthetic single-jump swipe emits no intermediate move events,
    which is the documented reason the flick threshold and spring-back feel are called
    device-verified-only in the source — feeding `touch_path` a handful of points spaced
    across the drag distance gets closer to the intermediate `onChanged` ticks a real
    finger produces and is more likely to cross the commit threshold reliably on a sim.
  - After the drag, assert via `onTableCount` (has the develop left the table) or
    `pocketAbsent` (has the cleartext original been crypto-shredded), per the step.
- **`rotateKey`** — not a UI control the orchestrator interacts with at all in the current
  implementation. It is performed by relaunching Sim A with `-ABBuildWorld -ABRekey` (see
  [Launching a sim as an account](#launching-a-sim-as-an-account)); the sequence step
  itself corresponds to that relaunch, not to a tap inside a running app. Its
  `keyVersionAdvanced` assert kind exists in the schema but is not backed by a real
  accessibility hook in v1 — treat it as an `eye`/device-only sign-off, per the schema's
  own guidance.
- **`wait`** — `control action:"wait"` for `args.seconds`, then re-read the tree to check
  for `args.until` (e.g. re-attach to B and re-import to see whether the new key is
  active). With no `keyActive` hook, this too resolves as an `eye` check today.

## Reading and asserting a checkpoint

For every checkpoint, regardless of action:

1. Front the sim that just acted (`control action:"attach"`).
2. Screenshot **both** sims into the run directory as `cp<n>_A.png` / `cp<n>_B.png` —
   screenshots are evidence for the report, not the verdict itself.
3. Read the tree (`ui_describe_all` / `read_page`, or the equivalent iOS-Simulator MCP
   reader) on whichever sim the step concerns.
4. Evaluate the step's typed `assert` if it has one (exact match against the identifiers
   in [Executing each action](#executing-each-action)); when a step has `check:"tree"` and
   no `assert`, fall back to a free-text search of the tree dump for the state described
   in `expect`.
5. Append a checkpoint object to `verdicts.json` (step number, actor, action, `expect`,
   verdict, the two screenshot paths, and any notes).

Three verdicts, decided by the orchestrator, never by eyeballing a screenshot:

- **PASS** — the typed assert (or free-text search) evaluated true.
- **FAIL** — it evaluated false. Record both screenshots and name the exact mismatch (what
  was expected vs what the tree actually showed).
- **EYE** — the step's `check` is `"eye"` — a genuinely visual judgement the tree cannot
  make. Always flagged for Carl's look, **never** auto-PASSed even when the tree happens
  to look fine.

## Run modes: unattended and interactive

The same sequence files drive both modes; only the pacing changes.

**Unattended** runs every step with no pauses, start to finish, then runs
`node scripts/ab-rig/build-report.mjs <runDir>` once the sequence completes. This is the
every-build gate mode.

**Interactive** keeps both simulator windows visible (front whichever sim is acting at
each step), narrates each step in chat before and after executing it, then pauses at every
checkpoint and holds for one of:

- **Go** — continue to the next step.
- **Redo** — re-run the current step.
- **Log `<note>`** — attach a note to this checkpoint's tile (see
  [Findings discipline](#findings-discipline)).
- **Stop** — end the run; the report captures everything completed so far.

The default is to pause at **every** checkpoint; Carl can switch this to pause only on
FAIL and EYE checkpoints, so an all-green run of steps flows past without interruption.

## Findings discipline

A `Log <note>` at any checkpoint attaches the note to that checkpoint's tile in the run
report (alongside its PASS/FAIL/EYE chip and both screenshots) and collects it into an
end-of-run findings list. Per the project's issue-intake rule, these findings come back to
Carl **in the conversation, as session-stack items** feeding `wb-session-stack` — they are
**never** auto-filed as GitHub issues. Carl decides which, if any, get parked as issues
from there.

## Device-truth carve-outs and the one open question

No camera and no hardware Secure Enclave exist on a simulator, so:

- **Mode-A live capture** cannot run at all on a sim (there is no camera to feed it) and
  stays a permanent device-only sign-off.
- **The hardware-attested Secure Enclave ceremony** stays device-only; the sim exercises
  only the runtime-gated software key fallback every other on-device crypto path already
  uses on a simulator.
- **Blur coverage and melt naturalness** are always `check:"eye"` in the sequence files,
  never asserted from the accessibility tree — visual quality is not something a tree read
  can judge.

**The one genuinely unproven integration point to watch on the first real run: does the
real camera scene mount cleanly on a camera-less simulator?** The rig's entire design
depends on reaching the real `mainScene` (the actual camera, Clicks Hub, and Stream
surfaces) after sign-in, rather than a self-contained rig view — that is what makes it
prove the shipping app (ADR-0053). But no execution of this rig has yet exercised that
mount end-to-end on a camera-less sim. If the app crashes or hard-faults bringing up the
camera preview where there is no physical camera to bind to, a camera guard (skip or stub
the `AVCaptureSession` bring-up specifically when `DeviceEnvironment.isSimulator` is true)
will be needed before this rig can run unattended. Everything else in this runbook is
grounded in code already reviewed and merged; this one is not yet proven by an actual run.

## The report and the deep link

`node scripts/ab-rig/build-report.mjs <runDir>` reads that directory's `verdicts.json` and
writes a self-contained `<runDir>/report.html` — a dark filmstrip of every checkpoint,
each tile pairing Sim A over Sim B with its PASS/FAIL/EYE chip, any logged notes, and a
top-line pass/fail/eye summary. No external dependencies; the whole thing opens offline.
After a run finishes (unattended or interactive), deep-link Carl to the generated
`report.html`, per his standard artifact habit — and lead the chat verdict with the
one-line glance ("3/3", or "Re-key failed at step 4") before the link.
