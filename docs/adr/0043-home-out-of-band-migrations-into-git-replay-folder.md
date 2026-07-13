# ADR 0043 — Home out-of-band streaming migrations into git's replay folder (non-destructively)

*Status: Accepted (2026-07-13). myClick applies database migrations to the deployed Supabase staging branch by hand, via the MCP `apply_migration` tool (each recorded in `supabase_migrations.schema_migrations` under a **timestamp** version); git's [`supabase/migrations/`](../../supabase/migrations/) folder is a separate artifact — the **from-scratch replay script** used by `supabase db reset` and by any new project, applied in numeric filename order. The two are correlated by object **name**, not by version key, and CI never applies migrations. The **Slice-C/D streaming relay** control-plane (the `stream_blob` store, entitlement, publish/delivery gate, withdrawal/re-blur, retract/shred, TTL job, authorize-upload, etc.) was applied out-of-band to staging and **never committed to git's `migrations/`** — leaving a hole where the reserved `0039`–`0051` range was empty and `0052_streaming_click_settings` referenced stream tables that no git migration ever created. A fresh `supabase db reset` therefore could **not** reproduce the deployed backend. This ADR records how we fix that: **home the streaming batch verbatim into git's replay folder, in the reserved gap, in deployed apply order — and touch nothing on the deployed database.** The deployed `schema_migrations` is never re-stamped, repaired, or re-applied (the git↔DB version-key drift is expected under the `apply_migration` model and is harmless); the streaming SQL, captured verbatim on `chore/home-streaming-backend-from-staging`, is promoted into 13 **pure-integer** migrations `0039`–`0051` (letter-suffixed versions like `0045a` would be silently skipped by the CLI, which derives a migration's version from the leading digits, so the three immediate follow-on companions are merged verbatim into their parents and `list_my_published_stream` is folded into `0044`). Objects already reproduced by a **later** git migration are deliberately **not** re-homed (`my_actionable_counts` is recreated by `0067`; the `key_distribution` conflict-fix already lives in `0009`/`0031`) — homing them would re-introduce superseded definitions. The `stream-blob-url` edge function and `fetch_stream_blob_ciphertext`'s final shape stay with **workline X69** ([`feat/rats-and-mice`](../engineering/2026-07-13-x69-stream-deliver-sidecar-server-brief.md)): its `0073` does a full drop+create of that function (verbatim live body, incl. allow-own, plus the deliver-sidecar) and is the final definition on replay, so the intermediate `fetch_stream_blob_ciphertext_allows_own` patch is intentionally omitted and this batch is ordered ahead of `0073`. Verified statically: verbatim from staging, every FK target created earlier (no forward references), idempotent as originally authored, pure-integer versions matching the repo's proven convention. Non-destructive and fully reversible until merged. Owed, recorded not resolved: the repo already ships two files both numbered `0065` (a pre-existing CLI-ambiguity the replay will also hit), tracked separately; and a full `supabase db reset` replay-and-diff (needs a local Docker stack) as a belt-and-suspenders gate.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 Fix the replay folder, never the deployed bookkeeping](#21-fix-the-replay-folder-never-the-deployed-bookkeeping)
   - [2.2 Home the batch verbatim, in the reserved gap, in apply order](#22-home-the-batch-verbatim-in-the-reserved-gap-in-apply-order)
   - [2.3 Pure-integer versions only](#23-pure-integer-versions-only)
   - [2.4 Do not backfill objects a later migration already reproduces](#24-do-not-backfill-objects-a-later-migration-already-reproduces)
   - [2.5 X69 owns 0073 and the final fetch definition](#25-x69-owns-0073-and-the-final-fetch-definition)
   - [2.6 Verification](#26-verification)
3. [Alternatives considered and rejected](#3-alternatives-considered-and-rejected)
4. [Consequences](#4-consequences)
5. [Relates to](#5-relates-to)

## 1. Context

Two migration histories have drifted apart, and the drift is structural, not cosmetic.

**How migrations actually reach staging.** Per [`supabase/README.md`](../../supabase/README.md), migrations are applied to the deployed staging branch (`gjwsgizrruxhviuffhqj`) by hand through the MCP `apply_migration` tool. That tool records each migration in `supabase_migrations.schema_migrations` under a **timestamp** version (e.g. `20260627071259`), named after the migration. CI does **not** apply migrations — the two GitHub workflows are iOS-only. Git's `supabase/migrations/` folder is a **separate** artifact: the numbered, idempotent-where-sensible SQL that a *fresh* database replays in filename order (`supabase db reset`, or standing up a new project). So git and the deployed DB are correlated by object **name**, not by version key — the same object is `0052_streaming_click_settings` in git and `20260627071259` in the DB, and that is expected.

**The hole.** The Slice-C/D streaming relay — 16 migrations building `stream_blob` and its state enum, `stream_entitlement`, the storage bucket, the publish/delivery gate, withdrawal/re-blur, retract/admin-shred, the TTL shred job, rotation re-seal, authorize-upload, consent dials, and distribution revocation/epoch — was applied out-of-band directly to staging and **never committed to git's `migrations/`**. Git jumped straight from `0038_webauthn_recovery` to `0052_streaming_click_settings`, leaving `0039`–`0051` empty. The consequence is concrete: a fresh `supabase db reset` from git would produce a myClick **with no streaming backend**, and would in fact fail at `0052`, which references stream tables that were never created. Standing up production from git today would silently ship a broken relay.

**The capture-of-record.** A prior step homed the deployed streaming SQL verbatim to `supabase/recovered-from-staging/` on branch `chore/home-streaming-backend-from-staging` (not on `main`) — each file the exact `schema_migrations.statements` text — but deliberately **out of** the apply sequence, as an auditable capture only, with reconciliation flagged as an owed, careful follow-up. This ADR is that follow-up.

## 2. Decision

### 2.1 Fix the replay folder, never the deployed bookkeeping

The task is to make git's `migrations/` folder complete and correctly ordered so a from-scratch replay reproduces the deployed schema — **not** to reconcile version numbers on the deployed database. `supabase/README.md` states the rule outright: *do not run destructive `schema_migrations` reconciliation.* We honour it. Nothing is re-applied, re-stamped, or repaired on staging or prod; the git↔DB version-key difference is left exactly as it is, because under the `apply_migration` model it is expected and load-bearing on neither side. The entire change is additive files in git, reversible until merged.

### 2.2 Home the batch verbatim, in the reserved gap, in apply order

The 16 streaming migrations are promoted from the recovery capture into `supabase/migrations/` **verbatim** (they were authored as proper idempotent migrations — `create table if not exists`, guarded `create type` — and recovered byte-for-byte from `schema_migrations`). They land in the **reserved `0039`–`0051` gap**, in the same order they were applied on staging, so every intra-batch dependency is satisfied and the batch sits **before** `0052_streaming_click_settings` and the downstream git migrations (`0055`, `0065`) that reference streaming objects.

### 2.3 Pure-integer versions only

The Supabase CLI derives a migration's version from the **leading digits** of the filename (`^[0-9]+_`); a letter-suffixed version such as `0045a_…` does not match and is **silently skipped** on `db reset` — a latent correctness trap (grants/revokes and an RPC would go unapplied while the reset "succeeds"). So the batch uses **pure-integer versions exclusively**. Because 16 files must fit 13 slots before `0052`, the three *immediate follow-on companions* — `revoke_anon`, the shred-object storage-delete bypass, and the drop-old-`rotate_group_key`-overload — are **merged verbatim into their parent migrations** (they were applied seconds after their parents and are pure follow-ons), and `list_my_published_stream` (a later, order-flexible read RPC) is **folded into `0044`**. Net: 13 pure-integer files, `0039`–`0051`, each annotated with its source `schema_migrations` version.

### 2.4 Do not backfill objects a later migration already reproduces

A version-level diff first flagged three *non*-streaming objects as "missing from git" (`key_distribution_conflict_fix`, `my_actionable_counts_rpc`, and its `revoke_anon`). Checking lineage rather than trusting the diff showed they are **not** missing in any way that matters to a replay: git `0067` does a full drop+create of `my_actionable_counts`, and git `0009`/`0031` already carry the fixed `on conflict` partial-index targets the conflict-fix introduced. Their *original* creation migrations are absent only as history; the objects' final state is reproduced by later git migrations. **We do not backfill pure history** — homing the old versions would re-introduce superseded definitions. Only objects that **no** git migration produces get homed.

### 2.5 X69 owns 0073 and the final fetch definition

The `stream-blob-url` edge function and the canonical final shape of `fetch_stream_blob_ciphertext` belong to **workline X69** (`feat/rats-and-mice`). X69's `0073_deliver_stream_blob_sidecar` does a full `drop`+`create` of `fetch_stream_blob_ciphertext`, reproducing the live body verbatim (including the own-blob allow path) and adding the deliver-sidecar column, and it is the **final** definition on replay. Therefore this batch (a) does **not** home a competing edge-function or `0073` copy, (b) **omits** the intermediate `fetch_stream_blob_ciphertext_allows_own` patch (0073 supersedes it; the fresh-replay end state is identical), and (c) is numbered so its `fetch_stream_blob_ciphertext` (created in `0044`) is replaced last by X69's `0073`. The integration branch reproduces staging once both worklines merge.

### 2.6 Verification

The reconciliation is verified **statically**, and the static proof is strong because the files are verbatim from what built staging: every file's SQL is the exact `schema_migrations.statements` text; every FK target is created in an earlier-numbered file (no forward references); files are idempotent; versions are pure-integer, matching the `0001`–`0072` convention the repo already replays. A full end-to-end `supabase db reset` replay + schema-diff against staging is the belt-and-suspenders gate; it requires a local Docker stack and is recorded as available-on-demand rather than run here.

## 3. Alternatives considered and rejected

- **Reconcile the deployed `schema_migrations` (repair / re-stamp versions).** Rejected: explicitly forbidden by `supabase/README.md`, risky against staging *and* prod, and pointless — nothing replays against the existing DB by version, so the drift is harmless.
- **Append the streaming batch after the tail (`0074`+).** Rejected: breaks replay order. `0052_streaming_click_settings`, `0055`, and `0065` reference streaming objects; appended after them, the objects would not exist yet at replay.
- **Keep a clean 1:1 file-per-migration mapping with letter suffixes (`0045a`, `0051b`).** Rejected: the CLI silently skips non-integer versions (§2.3) — the reconciliation would look complete but replay incomplete.
- **Renumber `0052`–`0072` upward to open a clean integer block.** Rejected: renumbers ~21 in-flight files, collides with X69's `0073` and other worklines' migration numbers, and churns history for cosmetic gain.
- **Backfill the three non-streaming "strays" for historical completeness.** Rejected: their final state is already reproduced by later git migrations; homing the originals re-introduces superseded definitions (§2.4).

## 4. Consequences

- A fresh `supabase db reset` from git now reproduces the deployed streaming backend (with X69's `0073` merged) — production can be stood up from git without silently shipping a broken relay.
- **Going forward, the discipline is explicit:** a new migration is applied to staging via `apply_migration` **and** committed to `supabase/migrations/` in the same session, with a **pure-integer** version. The drift this ADR repairs happened precisely because applied SQL was never committed; keeping the two in lockstep prevents a recurrence. (A future hardening option — a CI check that every applied `schema_migrations` object name has a git migration — is noted, not adopted here.)
- The git↔DB version-key difference **remains, by design**: git is the replay source (numeric order), the deployed DB keeps its `apply_migration` timestamps. They are reconciled by object, not by version.
- A **pre-existing** duplicate — two committed files both versioned `0065` (`0065_revoke_capture`, `0065_stream_notification_delivery`) — is out of scope here and tracked separately; a real `db reset` will also exercise it.

## 5. Relates to

- [ADR-0016 — Streaming relay distribution and Light-Table publish](0016-streaming-relay-distribution-and-light-table-publish.md) — the feature whose control-plane this homes.
- [ADR-0041 — Encrypted blobs on Cloudflare R2](0041-encrypted-blobs-on-cloudflare-r2.md) and [ADR-0042 — Flow pricing](0042-flow-pricing-photographer-metered.md) — the migration/pricing work this reconciliation unblocks (a new streaming migration can now go through the git→staging flow cleanly).
- [`supabase/README.md`](../../supabase/README.md) — the deploy model and the "no destructive `schema_migrations` reconciliation" rule.
- `supabase/recovered-from-staging/README.md` (on branch `chore/home-streaming-backend-from-staging`, not `main`) — the capture-of-record this promotes.
- Workline X69 server brief — [`docs/engineering/2026-07-13-x69-stream-deliver-sidecar-server-brief.md`](../engineering/2026-07-13-x69-stream-deliver-sidecar-server-brief.md) — owner of `0073` and the final `fetch_stream_blob_ciphertext`.
