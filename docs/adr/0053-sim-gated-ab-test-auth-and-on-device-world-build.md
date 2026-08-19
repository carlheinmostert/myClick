# ADR 0053 — Sim-gated A-B test auth, and the on-device world build (AMENDED 2026-07-26 — the simulator gate is gone; DEBUG is the gate)

*Status: **Accepted** (2026-07-24), **amended** (2026-07-26) — and **recovered onto `main` on 2026-08-19**, because the
original was never committed here. This document is not a fresh proposal and not an after-the-fact rationalisation: the
ADR was genuinely written at the time, in two commits on the code branch `chore/ab-rig-tooling` — `42b62805`
(2026-07-24, "ADR-0053 sim-gated A-B test-auth + on-device world build", 254 lines) and `3134cadf` (2026-07-26,
"ADR-0053 amended — rig gates on DEBUG, not simulator-only"). That branch never merged, so the document never reached
`main`, which is the canonical home for documents. It is the exact failure the house rule warns about — no spec doc
lives unmerged in a worktree, they get lost — and it left `docs/adr/` jumping 0052 to 0054 while three places in the
code went on citing 0053 as though it existed. **What is recorded below is the original text, re-verified line by line
against `origin/staging` on 2026-08-19 and corrected where the world had moved on.** Four things were corrected or
added, each flagged inline: the `is_test_rig` migration is `0100`, not `0095` (the branch was renumbered before it
landed); a sixth rig source file, `ABRecognitionDiagnostics.swift`, joined the set after the original was written;
every Debug build points at the **staging** Supabase deployment, which the original never noticed and which is the
second half of the safety answer; and the original's claim that absence from a Release binary was "verified by a
Release-configuration build" is **not corroborated by anything in the repository** and has been replaced with the
build-settings evidence that is checkable. Three things are marked as still needing Carl — see
[§7](#7-where-this-record-is-thin). No key, no ciphertext and no protocol boundary moves; there is no `PROTOCOL.md`
change.*

*Note on the title. The filename says "sim-gated", which is what was decided on 2026-07-24 and undone on 2026-07-26.
The filename and number are kept exactly as they are because `ios/MyClick/MyClickApp.swift` and
`ios/testbench/ab-rig/RUNBOOK.md` already cite them; the body states the current, amended rule.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 The sign-in is a token-hash exchange, compiled only into Debug builds](#21-the-sign-in-is-a-token-hash-exchange-compiled-only-into-debug-builds)
   - [2.2 The launch flags deliberately avoid the rig-suffix pattern, so the real sign-in gate runs](#22-the-launch-flags-deliberately-avoid-the-rig-suffix-pattern-so-the-real-sign-in-gate-runs)
   - [2.3 The world is built on the device, at run time](#23-the-world-is-built-on-the-device-at-run-time)
   - [2.4 Test-account safety is enforced by the database, not by the app](#24-test-account-safety-is-enforced-by-the-database-not-by-the-app)
3. [Required behaviour](#3-required-behaviour)
4. [Can this reach a shipping build?](#4-can-this-reach-a-shipping-build)
5. [Amendment, 2026-07-26 — the simulator condition is removed](#5-amendment-2026-07-26--the-simulator-condition-is-removed)
6. [What is owed](#6-what-is-owed)
7. [Where this record is thin](#7-where-this-record-is-thin)
8. [Out of scope](#8-out-of-scope)
9. [Provenance, and how this document was recovered](#9-provenance-and-how-this-document-was-recovered)
10. [Relates to](#10-relates-to)

---

## 1. Context

The A-B rig exists so that two simulators — or now two phones — can play both sides of a conversation between two
accounts without a person tapping through both by hand. What it is testing is the part of myClick that is hardest to
test any other way: recognition sharing between accounts, group-key distribution, cross-Click content-key re-wrapping,
Stream delivery. There is no compiled driver; `ios/testbench/ab-rig/RUNBOOK.md` calls itself the executable spec, and
the choreography for each flow lives in `sequences/*.json`.

That is only worth anything if the rig drives the **real app** — the real sign-in gate dismissing for a real reason, the
real camera and Clicks Hub mounting afterwards, real RPCs and real on-device cryptography building the world. A rig that
mounts its own screen and seeds its own data proves nothing about what ships.

Two patterns for Debug-only surfaces already existed in the codebase, and this rig deliberately reuses neither
unmodified:

- `DeviceEnvironment.isSimulator` (`ios/MyClick/Crypto/DeviceEnvironment.swift`) is the existing **runtime** simulator
  check, used to gate the Secure-Enclave software fallback. It is a runtime check rather than a compile-time one on
  purpose: a `#if targetEnvironment(simulator)` branch is invisible in a device binary and therefore cannot be tested.
- `MyClickApp.debugRigActive` (`ios/MyClick/MyClickApp.swift:489` on `origin/staging`) is the established rig-detection
  pattern: any launch argument ending in `Rig`, `Repro`, or `Probe` suppresses the root sign-in gate, so a
  self-contained test surface can mount with no auth and no camera. Every other Debug rig uses that suffix on purpose,
  because those rigs are not testing sign-in — they are testing something downstream of it.

This rig's whole point is the opposite. It has to prove sign-in itself, the real main scene, and a world built from real
device-bound key material. Borrowing the suffix pattern would have made it easy to write and structurally
uninformative. This ADR records the shape chosen instead, and the boundaries that make it safe to point at real
Supabase infrastructure.

## 2. Decision

### 2.1 The sign-in is a token-hash exchange, compiled only into Debug builds

The rig signs in by exchanging a magic-link **hashed token** that a service-role helper minted out of band, through
GoTrue's `verifyOTP(tokenHash:type:.email)`, wrapped as `AuthService.signInWithTokenHash(_:)`
(`ios/MyClick/Backend/AuthService.swift:124` on `origin/staging`). No email round trip, no deep-link callback.

This is not a bespoke authentication path. It is the **same** `verifyOTP(tokenHash:type:)` primitive the passkey sign-in
already uses at its step 5 — a server-minted token turned into a first-class session the SDK persists and refreshes.
Reusing it was the point: no second door through `AuthService`.

The only caller is `ABTestEntry.signInIfPresent`, and its only call site is the launch sequence in
`MyClickApp.swift:746`, inside a compile-time `#if DEBUG` block that opens at line 731:

```swift
#if DEBUG
if let abConfig = ABTestConfig.fromLaunchArguments() {
    await ABTestEntry.signInIfPresent(abConfig)
}
#endif
```

As originally accepted on 2026-07-24 this block also carried a runtime `DeviceEnvironment.isSimulator` condition. That
condition was removed on 2026-07-26 — see [§5](#5-amendment-2026-07-26--the-simulator-condition-is-removed). It never
made the difference to what ships, because the whole block sits inside `#if DEBUG` either way.

The service-role key that mints the token (`scripts/ab-rig/mint-session.mjs`, via
`auth.admin.generateLink({type:'magiclink'})`) exists only in the helper script's environment at run time and is never
committed.

### 2.2 The launch flags deliberately avoid the rig-suffix pattern, so the real sign-in gate runs

`ABTestConfig` parses `-ABTestAccount`, `-ABTestTokenHash`, `-ABBuildWorld`, `-ABRole`, `-ABClickName`,
`-ABPersonName`, `-ABPeerEmail`, `-ABImportFixture` and `-ABRekey`. None of them ends in `Rig`, `Repro` or `Probe`.

Because none matches, `debugRigActive` stays false for every rig launch, the real sign-in gate mounts exactly as it
would for a real person, and it dismisses only because `session.refreshAndProvision()` genuinely succeeded over the
token-hash session. The gate is exercised and dismissed honestly, not suppressed. Afterwards the app falls through to
the real main scene — the actual camera, Clicks Hub and Stream — never a stand-in view. **The naming choice is the
enforcement mechanism**, which is why it is written down here rather than left to be rediscovered.

The trap is sharper than it looks: `debugRigActive` scans every launch-argument **value** as well as every flag name.
`-ABClickName "AB Rig Click"` is safe only because it ends in "Click"; a value ending in "Rig" would silently suppress
the very gate the rig exists to prove.

### 2.3 The world is built on the device, at run time

`ABWorldBuilder` (`ios/MyClick/Debug/ABRig/ABWorldBuilder.swift`) runs the real `enrol_person` RPC and the real
group-key distribution using this account's own identity key. On a simulator that is the same `DeviceEnvironment`-gated
Secure-Enclave software fallback every other cryptographic path uses there — never a server-side stand-in key. The
reason is simple: these operations are bound to the account's identity key, so they cannot be faked from the server
side and still mean anything.

Per `-ABRole`:

- The admin account creates or reuses a shared Click of category `.peer` — deliberately not the family Click, because
  only a peer-category Click is streaming-capable and shareable across accounts.
- Person P is enrolled into the account's **family** Click first (real detect, align and embed on the staged enrolment
  image, written through the real `EnrolmentBackendWriter`), then explicitly cross-Click-opted into the shared peer
  Click, which performs a **real** content-key re-wrap under that Click's current group-key version — the same
  `optInPerson` re-wrap a real parent's opt-in performs.
- Membership admission and photographer-role convergence run through `ABMembershipReconcile.admin`, which is
  idempotent: it admits whatever is pending and approves whatever request is outstanding, and a settled world calls
  nothing. That is what lets the orchestrator converge the two-sided grant across repeated relaunches of both sides,
  instead of needing one perfectly coordinated pass.

### 2.4 Test-account safety is enforced by the database, not by the app

`account.is_test_rig` is a `boolean not null default false` column, true only for the two throwaway rig accounts, set by
a one-shot backfill by email in the same migration.

> **Corrected 2026-08-19.** The original ADR named this migration `0095_test_rig_account_flag.sql`. It is
> **`0100_test_rig_account_flag.sql`** — the branch was renumbered before it landed. On `origin/staging`, `0095` is
> `0095_correct_admitted_at_join_window_self_references.sql`, an unrelated migration. The RUNBOOK carried the same
> error and was corrected on 2026-08-05 by `40467c1a`; this document had no such correction because it was not here to
> receive one.

`reset_test_account_world` is a canonical function ([ADR-0050](0050-canonical-function-files-one-file-per-function.md))
at `supabase/schema/functions/reset_test_account_world.sql`. It raises for any account whose `is_test_rig` is not
exactly true — written as `is distinct from true`, so it catches an unflagged real account **and** a non-existent
account id alike. Execute is revoked from `public`, `anon` and `authenticated` and granted to `service_role` only. The
sole caller is the service-role `reset-world.mjs` helper.

It never deletes rows itself. It orchestrates the existing `delete_person`, `leave_click` and `delete_click` primitives,
acting transaction-locally as the target account, so every consent and tombstone invariant those already enforce holds
for a rig teardown exactly as it does for a real person deleting their own data.

No test biometrics ever ship in the app bundle. `ABRigStaging` reads enrolment images and Mode B import fixtures from
the app's Documents container, put there at run time by the driver via `xcrun simctl` — never bundled at build time.

## 3. Required behaviour

- `AuthService.signInWithTokenHash` is reachable only via `ABTestEntry.signInIfPresent`, itself called only inside
  `#if DEBUG`. That is the sole gate as amended; originally it was `#if DEBUG` **and** `DeviceEnvironment.isSimulator`,
  both required. The same wrap applies to the post-provision call site (`MyClickApp.swift:770`) and to every source file
  under `ios/MyClick/Debug/ABRig/`.
- No flag `ABTestConfig` recognises may end in `Rig`, `Repro` or `Probe` — and neither may any **value** passed to one.
  Break that and `debugRigActive` suppresses the sign-in gate, and the rig quietly stops proving the thing it exists for.
- A rig launch requires **both** `-ABTestAccount` and a `-ABTestTokenHash` minted by the service-role helper against an
  `is_test_rig`-flagged account. An ordinary Debug launch without those flags is untouched by any of this.
- The world build always runs on the device against real RPCs and real on-device cryptography. It is never replaced with
  server-seeded rows standing in for a live enrolment or a live group-key wrap.
- The shared Click is always category `.peer`. A family Click must never be substituted; family Clicks cannot stream or
  share across accounts.
- `reset_test_account_world` must always raise when `is_test_rig` is not exactly true, including for an account id that
  does not exist. Any edit to that canonical file must preserve the raise.
- No face image or embedding belonging to a test identity is ever added to the app bundle or committed. Staging happens
  at run time into Documents, only.

## 4. Can this reach a shipping build?

**No.** This is the question the whole document turns on, so here is the answer with the evidence, and how to re-check
it.

The rig's sign-in is an authentication bypass in a product whose premise is passkey-backed identity. It is contained by
two independent structural facts, neither of which depends on anybody remembering a rule.

**First: `DEBUG` is not defined in any shipping configuration.** `ios/project.yml` on `origin/staging` declares three
build configurations, and sets `SWIFT_ACTIVE_COMPILATION_CONDITIONS` explicitly for each rather than inheriting a
default:

| Configuration | Compilation conditions | Where it goes | `DEBUG` defined? |
| --- | --- | --- | --- |
| `Debug` | `DEBUG MYCLICK_DEVELOPER MYCLICK_ACCOUNT_SWITCHER` | local builds, Carl's own device | yes |
| `ReleaseDev` | `MYCLICK_DEVELOPER MYCLICK_STAGING` | the **dev TestFlight** lane (`beta_dev`) | **no** |
| `Release` | `MYCLICK_DEVELOPER` | production TestFlight and the App Store | **no** |

`ReleaseDev` is the one worth being explicit about, because it is the configuration that could most plausibly have
slipped: the dev TestFlight build is a real distributed artifact that testers install. It is Release-derived and
non-Debug. Both TestFlight lanes are therefore non-Debug, and the rig is absent from both.

Every one of the six rig sources opens with `#if DEBUG` on line 1 and closes with `#endif` on its last line —
`ABTestConfig.swift`, `ABTestEntry.swift`, `ABWorldBuilder.swift`, `ABRigStaging.swift`, `ABFixtureImporter.swift` and
`ABRecognitionDiagnostics.swift` (the sixth was added on 2026-07-26 by `e95a7fed`, after the original ADR listed five).
`AuthService.signInWithTokenHash` and its error type are likewise inside `#if DEBUG`
(`AuthService.swift:106-130` and `153-160`). Both call sites in `MyClickApp.swift` are inside `#if DEBUG`. So in a
Release or ReleaseDev build the function does not exist, the caller does not exist, the launch-argument read does not
exist, and the flags mean nothing.

**Second — and the original ADR missed this entirely — a Debug build cannot reach production data at all.**
`ios/MyClick/Backend/SupabaseConfig.swift:33` selects the deployment on `#if DEBUG || MYCLICK_STAGING`: any Debug build,
and the ReleaseDev dev-TestFlight build, point at the **staging** Supabase project; only a true Release build points at
production. So even in the hypothetical where somebody ran a Debug build on a real phone with a minted token hash, the
account it could sign into is a staging account. The production deployment is not merely gated from this path — it is
not the deployment a Debug build talks to.

**How a reviewer re-checks it in one command**, from the repository root on `origin/staging`:

```
head -1 ios/MyClick/Debug/ABRig/*.swift && grep -n 'SWIFT_ACTIVE_COMPILATION_CONDITIONS' ios/project.yml
```

Every rig file must print `#if DEBUG`, and no `Release` or `ReleaseDev` line may contain `DEBUG`. The decisive version,
which actually asks the build system rather than reading the spec, is:

```
cd ios && xcodegen generate && xcodebuild -project MyClick.xcodeproj -scheme MyClick \
  -configuration Release -showBuildSettings | grep SWIFT_ACTIVE_COMPILATION_CONDITIONS
```

Expect `MYCLICK_DEVELOPER` and nothing else. (`xcodegen generate` first is not optional — the `.xcodeproj` is generated
and git-ignored.) Note that `ios/project.yml` on `main` is older than the copy on `origin/staging` and predates
`ReleaseDev`; run these against `origin/staging`, which is where the rig code lives.

**What is not claimed.** The original ADR asserted twice that absence from a Release binary was "verified by a
Release-configuration build". Nothing in the repository corroborates that a Release build was made and its symbols
inspected, so that claim has been removed rather than repeated. What is claimed above is what is checkable: the
compilation conditions, the guards, and the deployment pointer. If Carl wants the stronger statement on the record, the
run to make it true is a Release archive plus `nm` over the binary for `signInWithTokenHash` — see
[§6](#6-what-is-owed).

## 5. Amendment, 2026-07-26 — the simulator condition is removed

**What changed.** The `DeviceEnvironment.isSimulator` condition came off both call sites in `MyClickApp.swift`. The rig
now runs on any Debug build, simulator or real phone. Landed as `9184de82`, whose commit message says the amendment was
Carl-approved and had been authored in an earlier session and left uncommitted.

**Why.** The rig exists to make device verification cheap, and a simulator cannot settle the two questions that most
need a device:

- **Recognition match scores.** A simulator has no Neural Engine, so Vision's face-landmarks pass fails and embedding
  extraction falls back to the unaligned square-margin crop, which depresses match scores against what a real phone
  produces. A simulator-only rig could never validate real recognition thresholds.
- **Hardware-attested Secure Enclave keys.** On a simulator those run through the software fallback, not real
  attestation.

Gating the rig to the simulator locked it out of exactly the verification it was built to provide.

**Why it is still safe.** The boundary that protects a shipped app was never the simulator check — it is `#if DEBUG`,
which is unchanged, plus the staging-only deployment pointer described in [§4](#4-can-this-reach-a-shipping-build).
Defence in depth is otherwise untouched: a launch still needs both flags and a service-role-minted token for a flagged
account; `reset_test_account_world` still refuses anything not flagged; and the flag vocabulary still avoids the
suffixes, so the sign-in gate is exercised on a phone exactly as on a simulator.

**Residual risk, stated plainly.** A Debug build on a developer's own phone can now auto-sign-in to a flagged **test**
account given a freshly minted token hash, which the simulator check previously prevented. It cannot touch a real
person's account: the reset RPC refuses any account not flagged `is_test_rig`, the token must be minted with the
service-role key that lives only in a local env file, and a Debug build is pointed at staging in the first place. The
risk is accepted because the alternative is a rig permanently unable to prove device-only behaviour, which defeats it.

**What did not change.** The context, the suffix-avoidance rationale, the on-device world-build rationale, the
server-side test-account safety mechanism, and the out-of-scope list.

## 6. What is owed

Recovering this document surfaced work that is not done. None of it was carried out as part of writing this ADR.

1. **Five stale code comments still say the rig is simulator-only.** On `origin/staging`:
   `AuthService.swift:108`, `ABTestEntry.swift:5`, `ABRigStaging.swift:6`, `ABFixtureImporter.swift:8` and
   `ABWorldBuilder.swift:300` all read "DEBUG + simulator only". The amendment updated the two call-site comments in
   `MyClickApp.swift` and left every doc comment behind. A reader auditing the security boundary from those comments
   would conclude a runtime simulator check exists. It does not.
2. **The RUNBOOK repeats the same stale claim.** `ios/testbench/ab-rig/RUNBOOK.md:70` still states the path is
   "additionally gated at runtime on `DeviceEnvironment.isSimulator`".
3. **The Release-build verification has not been recorded.** See the end of
   [§4](#4-can-this-reach-a-shipping-build).
4. **The rig has still never been run end to end.** The RUNBOOK names one genuinely unproven integration point: whether
   the real camera scene mounts cleanly on a camera-less simulator. Everything else in it is grounded in merged code;
   that one is not yet proven by an actual run. So this ADR records a decision that is built and shipped in Debug, and
   not yet exercised.
5. **The citation and the cited document live on different branches.** The three citations are on `origin/staging`; this
   ADR is on `main`, where documents live. The relative link in the RUNBOOK resolves only in a tree that holds both.
   That skew is the same structural fact that lost the document in the first place.

## 7. Where this record is thin

Three things are genuinely not reconstructable from the code or the RUNBOOK, and are **not** filled in with plausible
reasoning here. They need Carl.

1. **Why the ADR was committed to a code branch instead of `main`.** The fact is established — `42b62805` and
   `3134cadf` are both on `chore/ab-rig-tooling`, which never merged. Whether that was a slip, or a deliberate decision
   to hold the document with the branch, is not recorded anywhere and is not guessed at.
2. **Whether the token-hash path should carry a second compile condition.** The containment in
   [§4](#4-can-this-reach-a-shipping-build) is `#if DEBUG` plus the fact that Debug points at staging. Nobody appears to
   have asked whether the sign-in should additionally require `MYCLICK_STAGING`, or assert `SupabaseConfig.isStagingBranch`
   at run time and fail loud otherwise — which would make "this can never authenticate against production" an explicit,
   testable property rather than a consequence of two settings that happen to line up. That question is open, not decided.
3. **Whether the Organisation-level test-rig work belongs to this ADR.** Migration `0126_organisation_test_rig_flag.sql`
   and the canonical functions `mark_test_organisation` and `reset_test_organisation` extend the same
   flag-and-refuse pattern to Organisations, and landed after this ADR was written. Whether they are within its scope or
   want their own record is not settled here.

## 8. Out of scope

- The driver and orchestrator scripts — minting the token hash, pushing fixtures via `simctl`, relaying the invite
  handoff between the two sides, calling the reset RPC. A separate task set.
- Any interface for the rig. There is none, by design: it never mounts its own view, so it is invisible to a real person
  by construction.
- Widening `reset_test_account_world` to `authenticated` for an in-app self-serve reset. The canonical function's own
  header marks this explicitly deferred.
- Choosing or tuning the fixtures, test identities or bench thresholds a given run uses. Those are run-time inputs, not
  decisions this ADR fixes.

## 9. Provenance, and how this document was recovered

**The decision itself** was built and merged on `feat/a-b-automated-testing` (tasks B1 to B8, plus the account-flag and
reset-primitive work). Original provenance list, re-checked on 2026-08-19 — all still resolve in this repository:
`e1696b35` (the `is_test_rig` flag and backfill), `f1a93cdb` (`reset_test_account_world`), `4b642673` (its SQL tests),
`2e42d3e1` (`ABTestConfig`), `92c2fdd2` (`AuthService.signInWithTokenHash`), `e69e4ebf` (`ABRigStaging`), `190642de`
(`ABWorldBuilder`), `e7e5c5e3` (`ABFixtureImporter`), `aba4451e` (orientation-aware fixture decode), `d8ed37a9`
(`ABTestEntry` wired into launch), `81b8c3bc` (the review-surface accessibility hook). Swift tests live at
`ios/MyClickTests/ABRig/`; the SQL suite is `supabase/tests/0100_reset_test_account_world.test.sql`.

**The amendment** is `9184de82` on `origin/staging`, 2026-07-27, "the rig runs on DEBUG device builds, not simulator
only". Note the two-day gap from the amendment's own date of 2026-07-26: the change was authored in an earlier session,
left uncommitted, and committed on the 27th because build 2229's on-device verification depended on it.

**This document** was recovered on 2026-08-19 from `42b62805` and `3134cadf`, then re-verified claim by claim against
`origin/staging` and `origin/main`. Its Library entry was recovered from the same commits. The corrections applied are
listed in the status block above and flagged inline where they occur. The trigger was a repository review that found
`docs/adr/` jumping 0052 to 0054 while `MyClickApp.swift:736` and `RUNBOOK.md` (lines 35 and 364) cited 0053 — a gap
also recorded independently in
[testing-across-the-console-phone-seam.md](../engineering/testing-across-the-console-phone-seam.md).

## 10. Relates to

- [ADR-0004 — Transient in-memory capture-quality snapshot](0004-transient-in-memory-capture-quality-snapshot.md) and
  [ADR-0047 — The Settings > Developer section ships in production, always](0047-developer-section-ships-in-production.md)
  — the build-configuration and developer-surface lineage this extends. ADR-0047 is the instructive contrast: there, a
  compile-out posture was recorded and never implemented, and live comments read it as accomplished fact. The same class
  of drift is present here in the five stale comments of [§6](#6-what-is-owed), which is why they are written down
  rather than assumed harmless.
- [ADR-0050 — One canonical file per database function, edited in place](0050-canonical-function-files-one-file-per-function.md)
  — `reset_test_account_world` is a canonical function under that convention, not defined inline in a migration.
