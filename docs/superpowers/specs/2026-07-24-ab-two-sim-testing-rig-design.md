# A-B Two-Sim Automated Testing Rig — Design

## Table of Contents

1. [Problem](#problem)
2. [The device-truth boundary](#the-device-truth-boundary)
3. [Backend and test accounts](#backend-and-test-accounts)
4. [Architecture](#architecture)
5. [Verdict model](#verdict-model)
6. [Run modes: unattended and interactive](#run-modes-unattended-and-interactive)
7. [Review surface](#review-surface)
8. [Test sequence design](#test-sequence-design)
9. [The three flows](#the-three-flows)
10. [Assertion affordances](#assertion-affordances)
11. [What we reuse](#what-we-reuse)
12. [Scope and phasing](#scope-and-phasing)
13. [Risks and device-only carve-outs](#risks-and-device-only-carve-outs)

---

## Problem

Cross-account A-B testing — the flows that prove myClick's core thesis (one account
enrols a person, a *different* account on a *different* device recognises that person
when it captures) — is done by hand across two iPhones today. It is the most valuable
testing we do and the most painful: it needs two accounts, two devices, and a human
driving both. Carl cannot do it every build.

Goal: turn the manual two-phone dance into an **automated two-simulator gate** that runs
the meaningful A-B flows, asserts them, and produces a reviewable report — so the manual
device run shrinks from *every time* to *rarely* (only for the hardware-attested final
sign-off).

## The device-truth boundary

A simulator has **no camera** and **no Secure Enclave**. Consequences, and how the design
respects them:

- **No camera.** Mode A live capture cannot run on a sim. We use **Mode B import of a
  fixture photo** as the stand-in for "User B takes a photo of A's kid." If Mode-B-on-sim
  proves awkward for a given step, we seed the encrypted pocket directly, the way the
  existing Light Table simulator repro already does.
- **No Secure Enclave.** Keys use the app's existing software fallback, gated at runtime by
  `DeviceEnvironment.isSimulator`. The cross-account crypto path therefore *runs* on sim,
  but the keys are software, not hardware-attested.
- **Standing law: real touches for verdicts.** The sim rig is a **gate** that catches
  regressions; it is never the final word on anything camera- or hardware-crypto-shaped.
  Those judgements stay on real phones and are surfaced explicitly (see the `EYE` verdict
  in [Verdict model](#verdict-model)).

Net: green-on-sim means "the app logic, RPC handshake, sharing, and recognition wiring are
intact" — which is 90% of what breaks — and tells Carl a device run is *worth doing* and
likely to pass.

## Backend and test accounts

The two sims run against **staging** (the same backend the phones test against, so a green
sim run is predictive of device behaviour). The rig owns **two dedicated task accounts**,
Account A and Account B, provisioned specifically for A-B testing.

Reset is **scoped to those two accounts only** — their Clicks, memberships, enrolments, and
pockets are reset to the known scenario at the start of each run. We never `TRUNCATE`
staging, so concurrent work on staging is undisturbed. Reset goes through the enumerated
`SECURITY DEFINER` RPCs (no direct DB access), consistent with the rest of the codebase.

## Architecture

Three parts. Nothing here touches the App Store build — the rig is `#if DEBUG` +
simulator-gated throughout, in the same style as the existing dev rigs (ADR-0004).

**1. Scenario reset + build (two honest halves).** Recon confirmed a scenario *cannot* be
seeded purely server-side: `enrol_person` and group-key distribution require the
**device-held identity key**, so raw SQL/RPC can mint accounts and a Click but physically
cannot create the encrypted key-wraps that let B decrypt A's person (the existing
`streaming-ui-staging-demo.sql` documents this exact "live-crypto provisioning gap"). So the
seed is two parts:

- **Reset (server-side, new RPC).** An account-scoped `reset_test_account_world` RPC that
  tears Accounts A and B back to baseline, orchestrating the existing primitives
  (`delete_person` + its 0094 tombstone, `delete_click`, `remove_member`). Guarded to refuse
  any account not flagged as a test-rig account. This is the one net-new server primitive.
- **Build (on-device, existing RPCs).** The world is built *on the sims* through the real,
  already-existing RPCs run by the signed-in account — `create_click`, `enrol_person`,
  `create_invite`/`join_click`/`admit_member`, `propose_capture`/`accept_capture`,
  `rotate_group_key`/`distribute_group_key`. This is a feature, not a tax: every run
  exercises the *actual* cross-account crypto handshake — the exact thing we are proving.

**2. The A-B launch-arg rig (client-side).** Extends the `StreamingUIRig` convention, with
one critical difference the recon caught: every existing dev rig *suppresses* the sign-in
gate (any flag ending `Rig`/`Repro`/`Probe` skips auth via `MyClickApp.debugRigActive`). Our
rig is the opposite — it needs a **real authenticated session** and then the **real
`mainScene`** (camera scene), so its launch flags must deliberately **not** end in those
suffixes. Each sim launches with args declaring **which test account to be** (A or B) plus
its staging session token; the entry calls the existing non-interactive
`AuthService.setSession` (or `verifyOTP` on a magic-link `token_hash`) →
`AuthSessionModel.refreshAndProvision()`, then falls through to `mainScene`. A separate
`-ABImportFixture <name>` arg feeds a bundled fixture through the **real** `ModeBImporter`
(not a pocket bypass), so the recognition path genuinely runs. DEBUG- and
`DeviceEnvironment.isSimulator`-gated; fails **loud** if pointed at no real scenario. An ADR
is logged because it touches auth.

**3. The driver (replaces Carl's hands).** Boots two simulators, installs the debug app on
both, launches Sim A as Account A and Sim B as Account B with the seed args, drives the
declarative test sequence, asserts each checkpoint from the accessibility tree, screenshots
every checkpoint, and emits the run report. Invoked on demand ("run the A-B pass"). Runs in
one of two modes — see [Run modes](#run-modes-unattended-and-interactive).

## Verdict model

**Screenshots are evidence, not the verdict.** Passing must not depend on Carl eyeballing
frames, or the rig has saved him nothing. The driver asserts each checkpoint
programmatically from the accessibility tree and decides the verdict itself. Three types:

- **PASS** — asserted true. No action.
- **FAIL** — asserted false. Reported with the exact step and both sims' screenshots.
- **EYE** — a genuinely *visual* judgement the tree cannot make (does the blur cover the
  face, does the whole-body melt read naturally). Flagged for Carl's look. This is where the
  device-truth law lives inside the rig.

## Run modes: unattended and interactive

The same test sequence runs in either of two modes; the sequence files are identical, only
the driver's pacing changes.

**Unattended (gate) mode.** Runs the flows end to end with no stops, emits the report. This
is the every-build gate.

**Interactive (watch) mode.** Both simulators are visible on Carl's screen (booted
Simulator windows; the driver fronts the currently-acting sim so it is the one in view).
The driver **narrates each step in chat** before and after executing it, then **pauses at
each checkpoint** and holds until Carl acts:

- **Go** — continue to the next step.
- **Redo** — re-run the current step (e.g. after he watched it and wants another look).
- **Log `<note>`** — attach a note to this checkpoint (see below).
- **Stop** — end the run; the report captures everything up to here.

By default it pauses at **every** checkpoint; Carl can switch it to pause **only on FAIL and
EYE** checkpoints so all-green steps flow past without interruption.

**Logging issues as we go.** A `Log <note>` at any checkpoint attaches the note to that
tile in the run report (a fourth annotation alongside PASS/FAIL/EYE) with both sims'
screenshots, and collects it into an **end-of-run findings list**. Per the project's
findings rule, these come back to Carl **in the conversation as session stack items** — they
are *not* auto-filed as GitHub issues. Carl decides which, if any, get parked as issues. The
interactive log feeds the `wb-session-stack`, keeping issue intake exactly where the project
wants it.

## Review surface

Two surfaces, generated every run:

- **Chat verdict table** — a one-line-per-flow glance ("3/3" or "Re-key failed at step 4").
- **HTML run report** — a self-contained filmstrip: every checkpoint as a tile pairing
  Sim A (top) over Sim B (bottom), flow-level PASS/FAIL/EYE chips, and a top-line summary.
  Clicking a tile shows both full screenshots. Deep-linked to Carl (his standard
  deep-link-to-artifact habit).

## Test sequence design

The choreography is **data-driven**, not hardcoded in the driver — extending the test
bench's existing `testcases.json` + `ground-truth` + `fixtures` philosophy. An A-B flow is a
declarative **sequence**: a screenplay with two actors (Sim A, Sim B) and a narrator (the
driver) that checks state between beats.

Each step names:

- **Actor** — Sim A or Sim B
- **Action** — what they do
- **Expected** — what should then be observable
- **Check** — how it's verified (`tree` assertion, or `eye`)

Adding a step or a whole new flow means editing a sequence file, not the driver. Fixtures
and their ground truth (which face is P, which is a stranger) are **the bench's** — same
roster export, same fixtures, same 0.40 threshold, same ground-truth files. One source of
truth for "who is in the photo," reused by both the headless recognition bench and the live
A-B rig. The two rigs triangulate: if the bench says P matches but the rig says B didn't
recognise P, the break is in the sharing/app layer, not the matcher.

## The three flows

All three are built before the first green run (phasing option 1b).

**Recognition** (the crown jewel):

| # | Actor | Action | Expected | Check |
|---|-------|--------|----------|-------|
| 1 | Sim A | Enrol person P (seeded roster) | P appears in A's roster | tree |
| 2 | Sim B | Mode-B import fixture `P+stranger.jpg` | Import completes, Light Table opens | tree |
| 3 | Sim B | — | P kept, recognised-name marker shows P | tree (kept = 1, marker = P) |
| 4 | Sim B | — | Stranger obscured | tree (obscured >= 1) + eye |

**Light Table publish/shred** (rides on Recognition's import):

| # | Actor | Action | Expected | Check |
|---|-------|--------|----------|-------|
| 1 | Sim B | Open Light Table review of the imported photo | Review surface shows the develop | tree |
| 2 | Sim B | Flick the photo up to publish | Photo publishes | tree |
| 3 | Sim B | — | Blur covers the stranger's face | eye |
| 4 | Sim B | — | Original crypto-shredded out of the pocket | tree (pocket entry gone) |

**Re-key churn:**

| # | Actor | Action | Expected | Check |
|---|-------|--------|----------|-------|
| 1 | Sim B | Confirm B currently recognises P | B sees P | tree |
| 2 | Sim A | Remove the member / rotate the group key | Key version advances | tree |
| 3 | — | Wait for propagation | New key active on B within seconds | tree |
| 4 | Sim B | Re-import / re-render | B **no longer** recognises P under the new key | tree |

## Assertion affordances

The driver asserts from the accessibility tree. Recon established exactly what is already
readable and what must be added (each addition is small and dev-gated):

**Already exposed — read directly:**
- **Kept / obscured counts** — the on-table provenance pill exposes them via
  `lighttable.provenance.pill` / `lt-band-provenance-label` accessibility labels
  ("Kept N Obscured N Removed N"). Prerequisite: the sequence must first **flip the
  Provenance toggle** so the summary mounts — that becomes an explicit rig step.
- **On-table count** — `lt-band-status-chip` carries index/total and the kept/pending dot; a
  shred decrements it (an indirect shred signal).

**Must be added (small, labelled hooks):**
- **Recognised subject name.** The marker's `CaptionPill` currently has *no* accessibility
  label, so the recognised child's name is not readable — yet "P kept, marker = P" is the
  crown-jewel assertion. Add a labelled hook exposing the recognised subject identity per
  face on the review surface (`MarkerAnnotationView` / `LightTableInspectEditor`).
- **Positive shred signal (optional).** There is no shred event today — a shred is only
  observable as *absence* (pocket `loadAll` no longer returns the id, files gone, count
  decrements). The absence check is sufficient for v1; a dedicated DEBUG shred event in
  `EncryptedPocketStore` would upgrade it to a positive assertion.

**Actuation, not observation — inject drags, not taps:** publish (south flick), keep
(swipe-down), and discard (swipe-up cut) are raw `DragGesture`s with *no* accessibility
action. The driver cannot tap them; it must inject a **directional drag at coordinates**.
The run report and interactive mode account for this.

## What we reuse

- **`DevAccountSwitcher`** — real staging accounts held with per-account identity keys;
  switching genuinely re-keys the principal. The two-user mechanism, already proven.
- **`StreamingUIRig`** — the `#if DEBUG` + launch-arg dev-rig pattern: swap in past the
  camera scene, point at live staging, take real scenario UUIDs as launch args, fail loud.
- **`SimulatorDevStoreKeys`** — simulator gets its own dev store keys (separate-keys rule),
  which is also what lets the encrypted stores open on a sim with no Keychain entitlement.
- **`AuthService.setSession` / `AuthSessionModel.refreshAndProvision` / `Backend.crypto.repoint`**
  — the non-interactive session + per-account-key primitives the launch-arg sign-in reuses.
- **`ApiClient`** — the one-method-per-RPC wrapper; every build-the-world RPC already exists
  and is called through it (no direct DB, deny-all schema).
- **`ModeBImporter` / `ViewfinderModel.importImages`** — the real import pipeline the fixture
  import drives.
- **`ios/testbench`** — `testcases.json`, `ground-truth`, `fixtures`, roster export. The A-B
  fixtures and ground truth are the bench's. Recognition threshold binds to
  `Matcher.defaultThreshold` (**0.47**; occluded 0.55, corrected 0.57), never a literal.

## Scope and phasing

- **This workline:** scenario seed/reset + the A-B launch-arg rig + the driver (both
  unattended and interactive modes) + all three flows + the run report — a full green run of
  the three flows on two sims, watchable and pausable.
- **Explicitly deferred:** a compiled headless XCUITest target for CI. It would consume the
  *same* seed hooks this workline builds, so nothing here is throwaway; it is an incremental
  future upgrade, not part of this scope.

## Risks and device-only carve-outs

- **Test-auth path.** A DEBUG-only, simulator-gated launch-arg sign-in for the two reserved
  accounts is new and touches auth. It must be compiled out of the App Store build (ADR-0004
  style), hard-gated on `DeviceEnvironment.isSimulator`, and its launch flags must **not** end
  in `Rig`/`Repro`/`Probe` (or `debugRigActive` would suppress the gate and skip the auth we
  depend on). An ADR is logged. This is the one genuinely new security-adjacent surface.
- **Where the session tokens come from.** The rig needs a fresh staging session for each test
  account without a passkey ceremony. A small service-role helper mints a short-lived
  session (or magic-link `token_hash`) for a *named test-rig account only*, which the driver
  passes to the sim as a launch arg. No long-lived tokens are committed to the repo.
- **Reset must be self-limiting.** `reset_test_account_world` must refuse any account not
  explicitly flagged as a test-rig account, so a mis-pointed run can never wipe a real
  account's world.
- **Software keys, not hardware.** The sim exercises the software fallback; the
  hardware-attested Enclave ceremony stays device-only and is a permanent `EYE`/device
  carve-out.
- **Mode-B-on-sim path.** There is no launch-arg fixture import today; driving the system
  PHPicker via UI automation is fragile. So we add a DEBUG `-ABImportFixture` arg that feeds a
  bundled fixture through the **real** `ModeBImporter` (exercising recognise → obscure → seal),
  rather than tapping the picker. Direct-pocket seeding stays only as a last-resort fallback
  for a step that isn't testing recognition (it bypasses the pipeline).
- **Visual quality is never asserted.** Blur coverage and melt naturalness are `EYE` rows by
  design, tying back to the device-truth law.
