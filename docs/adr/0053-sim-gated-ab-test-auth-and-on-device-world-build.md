# ADR 0053 — Sim-gated A-B test-auth path and on-device world build

## Table of Contents

1. [Status](#status)
2. [Context](#context)
3. [Decision](#decision)
4. [Required behaviour](#required-behaviour)
5. [Security posture](#security-posture)
6. [Out of scope](#out-of-scope)
7. [Provenance](#provenance)

## Status

Accepted, 2026-07-24. Records decisions Tasks B1–B8 already built and shipped on
`feat/a-b-automated-testing`; this ADR is the standing record, not a proposal.

Note on numbering: the originating task brief expected `0052` to be the next free
ADR number (main topped at `0051` when the brief was written). By the time this
ADR was authored, `main` had gained `ADR-0052` ("opt_in_person accepts only an
identity-free consent marker, not free-text PII"), landed by unrelated work. This
document is `0053`, the true next-free number, confirmed against
`origin/main` at authoring time.

## Context

The A-B automated-testing rig exists to exercise myClick's real cross-account
cryptography — recognition sharing, group-key distribution, cross-Click
content-key re-wrapping, Stream delivery — end to end, on two simulators, without
a human tapping through both by hand. That is only a meaningful test if the rig
proves the **real app**: the real sign-in gate dismissing for a real reason, the
real camera and Clicks Hub mounting afterward, and real RPCs and real on-device
crypto building the world, not a stand-in surface or server-seeded fixture data.

Two established patterns already exist in the codebase for DEBUG-only
simulator-facing surfaces, and the rig deliberately does not reuse either of them
unmodified:

- **`DeviceEnvironment.isSimulator`** (`ios/MyClick/Crypto/DeviceEnvironment.swift`)
  is the codebase's existing runtime (not compile-time) simulator gate, used to
  gate the Secure-Enclave software fallback (PROTOCOL.md §3.1). Its own doc
  comment states the reasoning this ADR relies on: a compile-time
  `#if targetEnvironment(simulator)` check is invisible in a device binary and
  therefore untestable, whereas a runtime check reading `SIMULATOR_DEVICE_NAME` /
  `SIMULATOR_UDID` from the process environment ships in every build and can be
  unit-tested on both branches.
- **`MyClickApp.debugRigActive`** (`ios/MyClick/MyClickApp.swift`) is the
  established DEBUG-only rig-detection pattern: any launch argument ending in
  `Rig`, `Repro`, or `Probe` (plus two named diagnostic flags) suppresses the root
  sign-in gate so a self-contained test surface can mount as `rootView` with no
  auth and no camera. Every existing DEBUG rig branch uses this suffix
  convention on purpose, because those rigs are not testing sign-in — they are
  testing something downstream of it.

The A-B rig's whole point is different: it has to prove sign-in itself, the real
`mainScene`, and a world built from real device-bound cryptographic material.
Reusing the suffix-suppression pattern would have made the rig easier to write
and structurally uninformative — it would exercise nothing a real user's launch
exercises. This ADR is the record of the alternative shape chosen instead, and of
the server-side boundary that makes it safe to run against real Supabase
infrastructure.

## Decision

**1. Non-interactive sign-in is a token-hash exchange, double-gated to DEBUG
simulator builds only.** The rig authenticates by exchanging a service-role-minted
magic-link hashed token via GoTrue's `verifyOTP(tokenHash:type:.email)`, wrapped
in `AuthService.signInWithTokenHash(_:)` (`ios/MyClick/Backend/AuthService.swift`).
This is the same `verifyOTP(tokenHash:type:)` primitive `PasskeyService`'s
passkey sign-in already uses at its step 5 — not a bespoke, unaudited auth path.
The only caller is `ABTestEntry.signInIfPresent`, and the only call site for that
is `MyClickApp.swift`'s launch sequence, wrapped in both a compile-time
`#if DEBUG` block and a runtime `DeviceEnvironment.isSimulator` check:

```swift
#if DEBUG
if DeviceEnvironment.isSimulator, let abConfig = ABTestConfig.fromLaunchArguments() {
    await ABTestEntry.signInIfPresent(abConfig, session: session)
}
#endif
```

Never a device, never a Release build: the compile condition removes the code
path from a shipped binary entirely, and the runtime check independently stops
it dead even inside a Debug build that somehow ran on hardware. The service-role
key that mints the token hash (`scripts/ab-rig/mint-session.mjs`,
`auth.admin.generateLink({type:'magiclink'})`) lives only in the Group C helper
script's environment at run time and is never committed to git.

**2. The rig's launch-arg vocabulary deliberately avoids the `Rig`/`Repro`/`Probe`
suffix, so the real sign-in gate runs.** `ABTestConfig` parses
`-ABTestAccount`, `-ABTestTokenHash`, `-ABBuildWorld`, `-ABRole`, `-ABClickName`,
`-ABPersonName`, `-ABPeerEmail`, and `-ABImportFixture` — none of which ends in
the suffix `MyClickApp.debugRigActive` pattern-matches on. Because none of these
flags matches, `debugRigActive` stays `false` for every A-B launch, the real
`SignInGateOverlay` mounts exactly as it would for a real user, and it only
dismisses because `session.refreshAndProvision()` genuinely succeeds over the
token-hash session. The gate is exercised and dismissed the honest way, not
suppressed. Once dismissed, the app falls through to the real `mainScene` — the
actual camera, Clicks Hub, and Stream surfaces — never a self-contained rig view.
This is the property that makes the rig prove the shipping app rather than a
stand-in for it, and it is the reason this task's flags were named the way they
were: the naming choice is the enforcement mechanism.

**3. The world is built on device, at runtime, because identity-key-bound
operations cannot be faked from the server side.** `ABWorldBuilder`
(`ios/MyClick/Debug/ABRig/ABWorldBuilder.swift`) runs the real `enrol_person` RPC
and the real group-key distribution using this account's on-device identity key
— on the simulator, the same `DeviceEnvironment`-gated Secure-Enclave software
fallback every other on-device crypto path uses, never a server-side stand-in
key. Concretely, per `-ABRole`:

- The admin account creates (or reuses) a shared Click of category `.peer` —
  deliberately not the family Click, because only a peer-category Click is
  streaming-capable and cross-account-shareable.
- Person P is enrolled into the account's **family** Click first (real
  detect → align → embed on the staged enrolment image, written through the
  real `EnrolmentBackendWriter`), then explicitly cross-Click-opted into the
  shared `.peer` Click, which performs a **real** content-key re-wrap under the
  peer Click's current group-key version — not a shortcut, the same
  `optInPerson` re-wrap a real parent's opt-in performs.
- Membership admission and capture-role convergence are driven by
  `ABMembershipReconcile.admin`, which is explicitly idempotent: it admits
  whatever is pending and approves whatever capture request is outstanding, and
  a settled world calls nothing. The orchestrator relies on this to converge the
  two-sided grant (admin proposes, member requests/accepts) across repeated
  relaunches of both sims rather than needing a single coordinated pass.

**4. Test-account safety is enforced server-side, independent of the client-side
gate, and no test biometrics ship in the app bundle.** `account.is_test_rig`
(migration `0095_test_rig_account_flag.sql`) is a `boolean not null default
false` column; it is `true` only for the two throwaway rig accounts, set by a
one-shot email backfill in the same migration. `reset_test_account_world`
(canonical function, ADR-0050, at
`supabase/schema/functions/reset_test_account_world.sql`) raises for any account
where `is_test_rig` is not exactly `true` — a check written as `is distinct from
true` so it catches both a missing account row and a real, unflagged account.
Execute is granted to `service_role` only and revoked from `public`, `anon`, and
`authenticated`; the sole caller is the Group C service-role `reset-world.mjs`
helper. `reset_test_account_world` never deletes rows directly — it orchestrates
the existing `delete_person`, `leave_click`, and `delete_click` RPCs by acting
transaction-locally as the target account, so every consent and tombstone
invariant those primitives already enforce holds for a rig teardown exactly as it
does for a real user's own delete. Separately, no test biometrics (face images,
embeddings) are ever committed to the app bundle: `ABRigStaging`
(`ios/MyClick/Debug/ABRig/ABRigStaging.swift`) reads enrolment images and Mode-B
import fixtures from the app's Documents container, staged there at run time by
the Group C driver via `xcrun simctl` — never bundled at build time, never
shipped in the compiled app.

## Required behaviour

- `AuthService.signInWithTokenHash` is reachable in the launch path only via
  `ABTestEntry.signInIfPresent`, itself only called inside `#if DEBUG` **and**
  `DeviceEnvironment.isSimulator`. Neither gate alone is sufficient; both must
  hold.
- No `ABTestConfig`-recognised launch flag ends in `Rig`, `Repro`, or `Probe`.
  Any future flag added to this vocabulary must preserve that property, or
  `MyClickApp.debugRigActive` will suppress the sign-in gate and the rig stops
  proving what it exists to prove.
- The world build (`ABWorldBuilder`) always runs on device, against the real
  RPCs and real on-device crypto. It is never replaced with server-seeded rows
  or fixture data standing in for a live enrolment or a live group-key wrap.
- The shared Click `ABWorldBuilder` creates is always category `.peer`. A family
  Click must never be substituted, because family Clicks cannot stream or share
  cross-account.
- `reset_test_account_world` must always raise when `account.is_test_rig` is not
  exactly `true` for the target id — including for a non-existent account id.
  Any change to this function (per ADR-0050, edited in place at its canonical
  file) must preserve that raise.
- No face image or embedding belonging to a test identity is ever added to the
  app bundle or a git-tracked asset. Staging happens exclusively at run time
  into Documents.

## Security posture

- **Two independent client-side gates, not one.** `#if DEBUG` removes the
  code path from the compiled artefact; `DeviceEnvironment.isSimulator` is a
  runtime check that would still stop execution if a Debug build somehow ran on
  hardware. This mirrors the existing rationale for `DeviceEnvironment.isSimulator`
  itself (a compile-only guard is invisible and untestable on the branch that
  matters) rather than inventing a new argument for this feature.
- **A structural, server-side boundary as defence in depth beyond the client
  gate.** Even in the hypothetical where the token-hash sign-in path executed
  against a real deployment, `reset_test_account_world`'s hard gate on
  `account.is_test_rig` makes the destructive reset itself structurally
  incapable of touching a real account — the boundary does not rely on the rig
  never being misused, it relies on the database refusing.
- **No new, unaudited authentication primitive.** `verifyOTP(tokenHash:type:)`
  is the same primitive the passkey sign-in flow already exercises in
  production; this decision reuses it rather than adding a second code path
  through `AuthService`.
- **Secrets never enter git.** The service-role key that mints the token hash
  lives only in the Group C helper scripts' environment, sourced at run time.
- **Fail-loud throughout.** An invalid or expired token hash throws rather than
  falling back silently; `ABTestEntry.signInIfPresent` logs a fault and leaves
  no session on failure, so the launch gate falls to its normal signed-out
  state rather than a partially-authenticated one; `reset_test_account_world`
  raises rather than silently no-op'ing on an unflagged account.
- **No persistent biometric artefact ships with the product.** Enrolment images
  and fixtures are staged, not bundled — the same "embeddings only, never raw,
  never shipped" posture the product's architecture principles require of
  every capture path applies here to the test rig's own material.

## Out of scope

- The Group C driver/orchestrator implementation (the node scripts that mint
  the token hash, push fixtures via `simctl`, relay the invite handoff between
  the two sims, and call `reset_test_account_world`) — a separate task set, not
  restated here.
- Any UI or UX for the rig. There is none by design: the rig never mounts a
  self-contained view (Decision §2); it is invisible to a real user by
  construction.
- Widening `reset_test_account_world` to `authenticated` for an in-app
  self-serve reset. The canonical function's own header comment marks this as
  explicitly deferred, not decided here.
- Production or TestFlight distribution of any part of this path. It exists
  only for a Debug configuration launched on a Simulator; it never reaches a
  device build or a shipped binary.
- Choosing or tuning the specific test fixtures, canonical test identities, or
  bench thresholds used by a given rig run — those are run-time inputs to
  `ABRigStaging`, not decisions this ADR fixes.

## Provenance

This ADR records decisions already built and merged into `feat/a-b-automated-testing`
(Tasks B1–B8, plus the account-flag and reset-primitive work of Group A):

- `e1696b35` — `feat(a-b-rig): add account.is_test_rig flag + email backfill (migration 0095)`
- `f1a93cdb` — `feat(a-b-rig): reset_test_account_world orchestrating primitive (service_role, is_test_rig-gated)`
- `4b642673` — `test(a-b-rig): reset_test_account_world refuses unflagged + tears down flagged world (0095)`
- `2e42d3e1` — `feat(a-b-rig): ABTestConfig pure launch-arg parser + tests`
- `92c2fdd2` — `feat(a-b-rig): AuthService.signInWithTokenHash for non-interactive rig sign-in`
- `e69e4ebf` — `feat(a-b-rig): ABRigStaging Documents staging + A→B handoff + tests`
- `190642de` — `feat(a-b-rig): ABWorldBuilder on-device convergent world build + admin-reconcile tests`
- `e7e5c5e3` — `feat(a-b-rig): ABFixtureImporter drives real ModeBImporter from a staged fixture`
- `aba4451e` — `fix(a-b-rig): decodeFixture uses orientation-aware ImageDecoding.decode (not ImageCodec)`
- `d8ed37a9` — `feat(a-b-rig): ABTestEntry wired into MyClickApp launch — sim sign-in, world build, import`
- `81b8c3bc` — `feat(a-b-rig): expose lighttable.marker.subject.<i> a11y hook on the review surface`

Test coverage lives at `ios/MyClickTests/ABRig/` — `ABTestConfigTests.swift`,
`ABRigStagingTests.swift`, `ABAdminReconcileTests.swift`,
`ABFixtureImporterTests.swift` — plus the SQL test suite covering migration
`0095` and `reset_test_account_world`.

Relates to:

- [ADR-0004 — Transient in-memory capture-quality snapshot](0004-transient-in-memory-capture-quality-snapshot.md)
  and [ADR-0047 — The Settings > Developer section ships in production, always](0047-developer-section-ships-in-production.md)
  — the build-config / dev-surface lineage this ADR extends: `DeviceEnvironment`'s
  runtime sim-gate and the DEBUG-flag posture both originate here.
- [ADR-0050 — One canonical file per database function, edited in place](0050-canonical-function-files-one-file-per-function.md)
  — `reset_test_account_world` is a canonical function edited under this
  convention, not defined inline in a migration.
