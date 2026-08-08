# A-B Two-Sim Automated Testing Rig — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn manual two-phone A-B testing into an automated two-simulator rig that runs the cross-account recognition, Light Table publish/shred, and re-key flows on staging, asserts each checkpoint from the accessibility tree, and produces a reviewable filmstrip report — watchable and pausable in interactive mode.

**Architecture:** Three coupled components. **Server** (→ staging): a self-limiting `reset_test_account_world` RPC + an `is_test_rig` flag. **App** (→ `feat/a-b-automated-testing`): a DEBUG, simulator-gated launch-arg sign-in that reaches the real camera scene, an on-device world-builder that drives the existing RPCs, a real-pipeline fixture import, and the accessibility hook that exposes recognised-subject identity. **Driver** (→ main, bench rule): declarative sequence files reusing the bench's ground-truth, orchestration + container-staging scripts, and an HTML report generator, driven by Claude via the iOS-Simulator MCP tools in both unattended and interactive modes.

**Tech Stack:** Swift/SwiftUI (app), Postgres SECURITY DEFINER RPCs (Supabase, staging), Node ESM scripts (`.mjs`), `xcrun simctl`, the iOS-Simulator MCP tools, self-contained HTML/JS report. Design spec: `docs/superpowers/specs/2026-07-24-ab-two-sim-testing-rig-design.md`.

## Global Constraints

- **No flag ends in `Rig`/`Repro`/`Probe`** — `MyClickApp.debugRigActive` suppresses the sign-in gate for those, and this rig REQUIRES a real authenticated session.
- **DEBUG + `DeviceEnvironment.isSimulator` gated** throughout; compiled out of the App Store build (ADR-0004 lineage).
- **No direct DB** — all data access via enumerated RPCs through `ApiClient`.
- **Recognition threshold binds to `Matcher.defaultThreshold` (0.47 today)** — never a literal, and never used as a decision value in the driver (the report only displays the passed-through value).
- **Reset is self-limiting** — `reset_test_account_world` raises for any account where `account.is_test_rig` is not true.
- **Home routing:** server (migration/RPC) **and** app both ride `feat/a-b-automated-testing` — they promote together to staging with the integ wave, and nothing in the app depends on the migration landing first. Only the main-homed pieces — driver/bench tooling (`ios/testbench/ab-rig/**`, `scripts/ab-rig/**`) and the ADR — land on `main` via a separate worktree (bench-canonical + docs-direct-to-main rules).
- **No emojis. No silent fallbacks. Comments track the code.**

## Locked interfaces (cross-task contract)

- **Launch flags** (DEBUG + sim gated): `-ABTestAccount <A|B>`, `-ABTestTokenHash <hash>`, `-ABBuildWorld`, `-ABRole <admin|member>`, `-ABClickName <text>`, `-ABPersonName <text>`, `-ABPeerEmail <email>`, `-ABImportFixture <name>`, `-ABRekey` (A-only rekey action, see reconciliation R4).
- **Auth:** `AuthService.signInWithTokenHash(_ tokenHash: String) async throws -> Session` wraps `client.auth.verifyOTP(tokenHash:type:.email)`. The entry calls it, then `AuthSessionModel.refreshAndProvision()` explicitly, then reaches `mainScene`.
- **Reset RPC:** `reset_test_account_world(p_account_id uuid) returns void`, SECURITY DEFINER, EXECUTE to `service_role`.
- **Canonical scenario values:** person **`lauren`**, click **`"AB Rig Click"`**, recognition fixture **`IMG_1844.HEIC`** (bench test-case 5; `ground-truth/5.json` = lauren recognised at index 1, stranger at index 0). Used identically by every component.

## Carl-supplied prerequisites (inputs only he has)

1. **Two staging rig-account emails** (`<A_EMAIL>`, `<B_EMAIL>`) — filled into migration 0095 and the mint/reset env (`AB_ACCOUNT_A_EMAIL`/`AB_ACCOUNT_B_EMAIL`); must be identical across both. Both accounts must have signed in once before 0095 is applied.
2. **Biometric fixtures** (gitignored, per the bench workflow): `ios/testbench/fixtures/roster.json` containing `lauren`, the `lauren` enrol portrait staged for on-device enrolment, and the recognition fixture `IMG_1844.HEIC` (lauren + a stranger) in `ios/testbench/input/`.

## Cross-section reconciliations (AUTHORITATIVE — override any group section that conflicts)

These resolve the consistency critic's 12 findings. Where a task below contradicts one of these, the reconciliation wins.

- **R1 — File relay is a real producer.** Add `scripts/ab-rig/stage-files.sh` and RUNBOOK steps using `xcrun simctl get_app_container <udid> camera.myclick.ios.dev.dev data` to: push the lauren enrol portrait into Sim A's `Documents/ab-rig/enrol/lauren.jpg` before A's build; relay A's `Documents/ab-rig/handoff/invite.json` out of A's container into Sim B's before B's member build; push `IMG_1844.HEIC` into Sim B's `Documents/ab-rig/fixtures/` before B's import. (Verify the real container bundle id against `xcrun simctl listapps` during implementation.)
- **R2 — Fixtures are Carl-supplied prerequisites** (above), reusing bench case 5 (lauren / IMG_1844.HEIC). Add a Group C task documenting the roster-export provenance and the staged enrol portrait; do not fabricate face data.
- **R3 — World-build is a convergent relaunch loop.** `buildWorld` is idempotent and re-run driven: A (create click + enrol lauren + invite) → B (join) → A (admit + distribute key) → B (request + accept capture) → A (distribute). The RUNBOOK codifies "relaunch `-ABBuildWorld` until settled" (settle signalled by a known a11y marker), and each sequence carries the multi-pass A/B build steps, not a single pass each.
- **R4 — Re-key: the marker flip is the automated gate.** The load-bearing automated assertion is B's marker flipping from `lauren` to stranger/absent after rotation (via the `lighttable.marker.subject.*` hook). Do NOT add a group-key-version a11y hook in v1; `keyVersionAdvanced`/`keyActive` become `eye`/device sign-offs. A drives the rotation via a new `-ABRekey` build action that calls `remove_member` + `rotate_group_key` through `ApiClient` (no UI-control hunt).
- **R5 — Canonical names everywhere.** Replace any `lauren`/`AB Rig Click`/`tc12_*` with `lauren` / `"AB Rig Click"` / `IMG_1844.HEIC`. (Pure arg-parser unit tests may keep arbitrary strings.)
- **R6 — Entry calls `refreshAndProvision()` explicitly** after `signInWithTokenHash`, per contract.
- **R7 — Assert markers by label, not position.** The driver asserts the set of subject *names* present on the review surface; the a11y hook must guarantee its label is the recognised name. Do not rely on positional face index matching ground-truth index.
- **R8 — `-ABPeerEmail` is consumed.** The relay uses it to choose which sim container receives the handoff; the admin build records it. Not a dead parameter.
- **R9 — The ADR homes on main** (worktree off main, registered in `docs/library/library.json` + rebuild). Not dual-committed to the feature branch.
- **R10 — `reset-world.mjs` honors `resetAccounts`** (accepts `A`/`B` labels; defaults to both) and surfaces the RPC's `is_test_rig` refusal clearly.
- **R11 — `recognition.json` gets an `openLightTable` step** before `confirmRecognised` (markers live on `LightTableInspectEditor`).
- **R12 — Email single-source-of-truth.** RUNBOOK prerequisites state the two emails must be identical across migration 0095 and the mint/reset env; a mismatch surfaces as the reset RPC's `is_test_rig` refusal.

---

## Group A — Server (reset RPC, test-account flag, mint/reset helpers surface)

> NOTE (shared contract for this group): the two rig-account emails are **Carl-supplied parameters**. Everywhere below they appear as the literal placeholders `<A_EMAIL>` and `<B_EMAIL>` (Sim A / Sim B inboxes). Carl replaces both before the migration is applied. Group C's `scripts/ab-rig/mint-session.mjs` and `reset-world.mjs` must use the **same two emails** — they are the one cross-file coupling between Group A and Group C.

> NOTE (function homing, ADR-0050): `reset_test_account_world` is a **canonical function file** under `supabase/schema/functions/`, NOT a migration body. Migration `0095` owns only the DDL (the `is_test_rig` column) and the one-shot email backfill. This matches `supabase/schema/README.md` ("What still belongs in a migration") and the `delete_person`/`delete_click` split we read.

> NOTE (posture, verified from `0012_auth_wiring.sql`): `public.account.id` has an FK to `auth.users(id)` and its random default was dropped, so every fixture that inserts an `account` row must first insert the matching `auth.users` row and supply `id` explicitly. The `0094` test already does this; the `0095` test mirrors it.

---

### Task A1: Migration 0095 — `account.is_test_rig` column + flag the two rig accounts by email

> RENAMED 2026-07-27: `supabase/migrations/0095_test_rig_account_flag.sql` was authored at ordinal `0095`, which `0095_correct_admitted_at_join_window_self_references.sql` had already claimed; `scripts/check-migration-ordinals.py` failed the duplicate. The file (and its paired test, which moves with its migration by house rule) now sits at **`0100`**. Every `0095` below — file paths, `\i` includes, `'0095 FAILED:'` assertion strings — is quoted verbatim as authored and refers to the file now at `0100`. This is a historical plan artifact; it is not being retro-fitted.

**Home:** staging (applied via the migration flow, ADR-0043)
**Files:**
- Create: `supabase/migrations/0095_test_rig_account_flag.sql`
**Interfaces:**
- Consumes: `public.account` (`0001_enums_and_core_entities.sql:53`); `auth.users(id, email)` and the `account.id = auth.users.id` FK (`0012_auth_wiring.sql:71`); the email→account resolution shape used by `get_account_id_by_email` (`lower(u.email)`).
- Produces: column `public.account.is_test_rig boolean not null default false`, consumed by the RPC in A2 and the test in A3.

- [ ] Step 1: Write the migration.

```sql
-- 0095_test_rig_account_flag.sql
--
-- The A-B automated testing rig needs a HARD, data-driven boundary so reset_test_account_world()
-- can tear down a test account's world while making it structurally impossible to run against a
-- real account. This migration owns that boundary's DDL: a boolean flag column on account,
-- defaulting FALSE (every real account is a non-test account), plus a one-shot backfill that flags
-- exactly the two long-lived rig accounts by email.
--
-- The reset RPC itself is a CANONICAL FUNCTION (ADR-0050) at
-- supabase/schema/functions/reset_test_account_world.sql — deliberately NOT defined here. This
-- migration owns only the column + the backfill (a historical data event; schema/README.md
-- "What still belongs in a migration").
--
-- Additive + idempotent: add column if not exists; the backfill only ever sets true.

-- ===========================================================================
-- 1. The flag. NOT NULL DEFAULT false so every existing and future account is a
--    non-test account unless explicitly promoted. Server-blind metadata (a boolean).
-- ===========================================================================
alter table public.account
  add column if not exists is_test_rig boolean not null default false;

comment on column public.account.is_test_rig is
  'A-B testing rig — TRUE only for the two throwaway automated-test accounts. reset_test_account_world() raises for any account where this is not TRUE, so the destructive reset can never touch a real account. Set by migration 0095''s email backfill; default FALSE for every real account.';

-- ===========================================================================
-- 2. Flag the two rig accounts by email (one-shot backfill; a historical event,
--    never re-derived). Resolve email -> account via auth.users
--    (account.id = auth.uid() = auth.users.id), the same route get_account_id_by_email
--    uses. Idempotent (only ever sets true).
--
--    >>> CARL: replace <A_EMAIL> and <B_EMAIL> with the two real rig-account emails BEFORE
--        applying. These are the two magic-link inboxes the rig signs in as (Sim A and Sim B),
--        and must match the emails used by scripts/ab-rig/mint-session.mjs + reset-world.mjs.
--        Both accounts MUST have signed in at least once (so their account row exists) before
--        this migration is applied — the backfill flags only rows that already exist. If a rig
--        account is recreated later, re-run this UPDATE (it is idempotent).
-- ===========================================================================
update public.account a
   set is_test_rig = true
  from auth.users u
 where u.id = a.id
   and lower(u.email) in (lower('<A_EMAIL>'), lower('<B_EMAIL>'));
```

- [ ] Step 2: Validate the ordinal.

```
python3 scripts/check-migration-ordinals.py
```
Expected: exits 0, no complaint about `0095_test_rig_account_flag.sql` (contiguous after `0094`, conforming `NNNN_` prefix).

- [ ] Step 3: MANUAL VERIFICATION (real assertion; needs a local stack with the migration chain applied — same environment the `0094` test documents). From the repo root:

```
psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 <<'SQL'
begin;
\i supabase/migrations/0095_test_rig_account_flag.sql
do $$
declare c int;
begin
  select count(*) into c
    from information_schema.columns
   where table_schema='public' and table_name='account'
     and column_name='is_test_rig' and data_type='boolean' and is_nullable='NO'
     and column_default = 'false';
  assert c = 1, '0095 FAILED: account.is_test_rig column absent or not boolean/NOT NULL/default false';
  raise notice 'PASS 0095 DDL: account.is_test_rig present, boolean, NOT NULL, default false';
end $$;
rollback;
SQL
```
PASS = the `NOTICE 'PASS 0095 DDL ...'` prints and psql exits 0. (The `<A_EMAIL>`/`<B_EMAIL>` backfill matches nothing here — `auth.users` is empty in this transaction — which is correct; the flag semantics are proven behaviourally in A3.)

- [ ] Step 4: Commit.

```
git add supabase/migrations/0095_test_rig_account_flag.sql
git commit -m "feat(a-b-rig): add account.is_test_rig flag + email backfill (migration 0095)"
```

---

### Task A2: Canonical function `reset_test_account_world` + register it in `config.toml`
**Home:** staging (canonical function applied after migrations by the schema/functions apply step; `[db.seed]` for fresh DBs)
**Files:**
- Create: `supabase/schema/functions/reset_test_account_world.sql`
- Modify: `supabase/config.toml` (insert the new path into the `[db.seed] sql_paths` list, between `request_guardianship.sql` and `resolve_live_activity_push_event.sql`)
**Interfaces:**
- Consumes: `public.delete_person(p_person_id uuid)` (guardian-gated, idempotent, honours the 0094 tombstone), `public.delete_click(p_click_id uuid)` (is_admin-gated), `public.leave_click(p_click_id uuid)` (self-scoped), `public.is_admin`/`public.is_guardian`, and `auth.uid()` reading `request.jwt.claim.sub`; the `account.is_test_rig` column from A1; tables `public.guardianship`, `public.membership`.
- Produces: `public.reset_test_account_world(p_account_id uuid) returns void`, SECURITY DEFINER, EXECUTE to `service_role` only — consumed by A3's test and by Group C's `scripts/ab-rig/reset-world.mjs` (`supabase.rpc('reset_test_account_world', { p_account_id })`).

- [ ] Step 1: Write the canonical function file.

```sql
-- public.reset_test_account_world
--
-- CANONICAL DEFINITION (ADR-0050). Edit this file in place; do NOT add a migration to change it.
--
-- HAND-AUTHORED, like _stream_notification_recipient_eligible: no migration defines this body as
-- literal text (the DDL it depends on — account.is_test_rig — lands in migration 0095; the body
-- lives only here). `scripts/sql_functions.py apply-order` reads the DIRECTORY, so this file is
-- deployed on every db reset / staging apply; `verify --live` reports it UNRESOLVED rather than
-- green, exactly as it does for the one other hand-authored file (schema/README.md "Known gaps").
--
-- WHAT IT IS. The A-B automated testing rig's world-reset primitive: it tears a single test
-- account's world back down to nothing before a run, by ORCHESTRATING the existing removal RPCs
-- (never by hand-deleting rows), so the 0094 tombstone semantics and every consent invariant those
-- primitives own are preserved. Invoked by the service-role reset-world.mjs helper before each run.
--
-- THE HARD BOUNDARY. It raises for ANY account whose is_test_rig is not TRUE (a real account, or a
-- non-existent id). This is the whole reason the flag exists: a destructive reset must be
-- structurally incapable of touching production data.
--
-- HOW IT REUSES THE PRIMITIVES. delete_person / delete_click / leave_click each gate on auth.uid()
-- (guardian / admin / self). This RPC takes p_account_id explicitly (the service-role caller has no
-- session), so it ACTS AS the target account for the duration by setting request.jwt.claim.sub
-- transaction-locally — the same become() shim the SQL tests use — then restores the prior value.
-- In production each RPC is its own transaction, so the restore is a formality; it keeps a
-- multi-statement caller's auth.uid() unsurprising.
--
-- Idempotent throughout: an already-empty account is a no-op success. delete_person is idempotent;
-- leave_click only transitions pending/active; delete_click is enumerated once per still-admin'd
-- Click within a run, and a re-run finds zero admin'd Clicks so it never re-raises.
--
-- NOTE on remove_member vs leave_click: remove_member is the ADMIN-ejects-ANOTHER primitive and is
-- NOT needed for a self-world reset — deleting a Click the account admins cascades every remaining
-- membership, and the account drops its OWN non-admin memberships via leave_click.
create or replace function public.reset_test_account_world(p_account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_is_rig    boolean;
    v_prior_sub text := current_setting('request.jwt.claim.sub', true);
    r_person    record;
    r_click     record;
    r_member    record;
begin
    if p_account_id is null then
        raise exception 'reset_test_account_world: account id must not be null';
    end if;

    -- HARD GATE. Only ever touch an account explicitly flagged as a test-rig account. `is distinct
    -- from true` catches BOTH a missing row (NULL) and a real account (false) and fails loud.
    select a.is_test_rig into v_is_rig
      from public.account a
     where a.id = p_account_id;
    if v_is_rig is distinct from true then
        raise exception
          'reset_test_account_world: account % is not a test-rig account (is_test_rig is not true) — refusing to reset',
          p_account_id;
    end if;

    -- Act AS the target account so the guardian/admin/self gates in the reused primitives resolve
    -- to it. Transaction-local; restored at the end.
    perform set_config('request.jwt.claim.sub', p_account_id::text, true);

    -- (1) Delete every person the account guards (delete_person: guardian-gated, idempotent, honours
    --     the 0094 distribution-withhold tombstone).
    for r_person in
        select g.person_id
          from public.guardianship g
         where g.account_id = p_account_id
    loop
        perform public.delete_person(r_person.person_id);
    end loop;

    -- (2) Leave every Click the account is a LIVE member of WITHOUT admin rights (leave_click:
    --     self-scoped, forward-only, idempotent).
    for r_member in
        select m.click_id
          from public.membership m
         where m.account_id = p_account_id
           and m.state in ('pending', 'active')
           and not m.is_admin
    loop
        perform public.leave_click(r_member.click_id);
    end loop;

    -- (3) Delete every Click the account ADMINS (delete_click: is_admin-gated; cascades remaining
    --     memberships + the Click's crypto). Enumerated once per admin'd Click, so no double-delete
    --     within a run; a re-run finds none.
    for r_click in
        select m.click_id
          from public.membership m
         where m.account_id = p_account_id
           and m.state = 'active'
           and m.is_admin
    loop
        perform public.delete_click(r_click.click_id);
    end loop;

    -- Restore the caller's prior principal (transaction-local).
    perform set_config('request.jwt.claim.sub', coalesce(v_prior_sub, ''), true);
end;
$$;

comment on function public.reset_test_account_world(uuid) is
    'A-B automated testing rig — tear a single flagged test account''s world down to nothing by orchestrating delete_person (each guarded person), leave_click (each non-admin membership) and delete_click (each admin''d Click). RAISES for any account where account.is_test_rig is not TRUE, so it can never touch a real account. SECURITY DEFINER; acts AS the target account via a transaction-local request.jwt.claim.sub so the reused primitives'' guardian/admin/self gates resolve; idempotent (already-empty account is a no-op). service_role EXECUTE only — the driver''s reset-world.mjs calls it with the service-role key.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- service_role ONLY: the sole caller is the service-role reset-world.mjs helper. (If an in-app
-- self-reset affordance is ever added, Task A4 widens this to authenticated.)
revoke execute on function public.reset_test_account_world(uuid) from public, anon, authenticated;
grant  execute on function public.reset_test_account_world(uuid) to service_role;
```

- [ ] Step 2: Register the file in `config.toml`. Insert this line into the `[db.seed] sql_paths` array **immediately after** `"./schema/functions/request_guardianship.sql",` and **before** `"./schema/functions/resolve_live_activity_push_event.sql",` (its alphabetical apply-order slot), matching the exact leading whitespace of the neighbouring lines:

```
  "./schema/functions/reset_test_account_world.sql",
```

- [ ] Step 3: MANUAL VERIFICATION (function installs cleanly + is in the apply-order). From the repo root, against a local stack with the migration chain **and** migration 0095 applied:

```
# (a) The function creates without error:
psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/schema/functions/reset_test_account_world.sql
# (b) apply-order (reads the directory) now lists it:
python3 scripts/sql_functions.py apply-order | grep -c 'reset_test_account_world.sql'
# (c) config.toml lists it exactly once, in the right slot:
grep -n 'reset_test_account_world.sql' supabase/config.toml
```
PASS = (a) prints `CREATE FUNCTION` / `GRANT` and exits 0; (b) prints `1`; (c) shows one line, positioned between `request_guardianship.sql` and `resolve_live_activity_push_event.sql`.

- [ ] Step 4: Commit.

```
git add supabase/schema/functions/reset_test_account_world.sql supabase/config.toml
git commit -m "feat(a-b-rig): reset_test_account_world orchestrating primitive (service_role, is_test_rig-gated)"
```

---

### Task A3: SQL contract test — reset tears down a flagged account, refuses an unflagged one
**Home:** staging (runs in the `SQL tests (supabase/tests)` CI gate — plain `psql -f`, transactional, rolled back)
**Files:**
- Create: `supabase/tests/0095_reset_test_account_world.test.sql`
**Interfaces:**
- Consumes: `supabase/migrations/0095_test_rig_account_flag.sql` and `supabase/schema/functions/reset_test_account_world.sql` (both `\i`-included inside the txn, mirroring `0094`'s test), plus `public.account`, `auth.users`, `public.person`, `public.guardianship`, `public.click`, `public.membership`, `public.membership_state`.
- Produces: a pass/fail gate on the A2 behaviour (no downstream consumers).

- [ ] Step 1: Write the failing test (it fails today because neither `0095` nor the function exists on the base chain).

```sql
-- 0095_reset_test_account_world.test.sql
--
-- Transactional contract test for the A-B rig reset primitive. Canonical function:
-- supabase/schema/functions/reset_test_account_world.sql; DDL: supabase/migrations/0095_test_rig_account_flag.sql.
--
-- PINS DOWN TWO THINGS:
--   (A) The HARD BOUNDARY: reset_test_account_world RAISES for an account whose is_test_rig is not
--       TRUE, and touches nothing.
--   (B) The ORCHESTRATION: for a flagged account it deletes each guarded person (delete_person),
--       deletes each admin'd Click (delete_click), and LEAVES each non-admin Click (leave_click),
--       and is idempotent on a second run.
--
-- Run from the REPOSITORY ROOT against a throwaway/local database with migrations applied:
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0095_reset_test_account_world.test.sql
--
-- TEST-RIG CHOICES (mirroring 0094's test): the migration + canonical function are applied INSIDE
-- this transaction (both idempotent) so the test asserts the canonical text; the closing ROLLBACK
-- restores prior state. The flag is set DIRECTLY on the account (not via the <A_EMAIL>/<B_EMAIL>
-- email backfill) so the RPC's gate is exercised in isolation from the placeholder emails.

begin;

\i supabase/migrations/0095_test_rig_account_flag.sql
\i supabase/schema/functions/reset_test_account_world.sql

do $$
declare
    v_flagged      uuid := gen_random_uuid();
    v_unflagged    uuid := gen_random_uuid();
    v_person       uuid := gen_random_uuid();
    v_click_admin  uuid := gen_random_uuid();   -- the flagged account ADMINS this Click
    v_click_member uuid := gen_random_uuid();   -- the flagged account is a NON-admin member here
    v_rows         integer;
    v_state        public.membership_state;
    v_raised       boolean := false;
    v_msg          text;
begin
    -- Both accounts are real principals (account.id FK -> auth.users, 0012). Flag ONE directly.
    insert into auth.users (id, email) values
        (v_flagged,   'ab-flagged@test.local'),
        (v_unflagged, 'ab-unflagged@test.local');
    insert into public.account (id, auth_ref) values
        (v_flagged,   'ab-flagged@test.local'),
        (v_unflagged, 'ab-unflagged@test.local');
    update public.account set is_test_rig = true where id = v_flagged;

    -- The flagged account's WORLD: a guarded person, a Click it admins, a Click it merely joined.
    insert into public.person (id, display_name) values (v_person, 'AB Person P');
    insert into public.guardianship (account_id, person_id, role)
        values (v_flagged, v_person, 'primary');

    insert into public.click (id, name, category) values
        (v_click_admin,  'AB Admin Click',  'family'),
        (v_click_member, 'AB Member Click', 'family');
    insert into public.membership (account_id, click_id, can_capture, is_admin, state) values
        (v_flagged, v_click_admin,  true,  true,  'active'),   -- admin of this Click
        (v_flagged, v_click_member, false, false, 'active');   -- plain member of this Click

    -- =====================================================================
    -- (A) REFUSE an unflagged account, and touch NOTHING.
    -- =====================================================================
    begin
        perform public.reset_test_account_world(v_unflagged);
    exception when others then
        v_raised := true;
        v_msg := sqlerrm;
    end;
    assert v_raised,
        '0095 FAILED: reset_test_account_world did NOT raise for an unflagged (is_test_rig=false) '
        'account — the destructive reset must refuse any non-test account';
    assert v_msg like '%not a test-rig account%',
        '0095 FAILED: reset raised but not with the expected refusal message; got: ' || coalesce(v_msg, '<null>');
    select count(*) into v_rows from public.person where id = v_person;
    assert v_rows = 1,
        '0095 FAILED: a refused reset must not delete anything (the flagged account''s person vanished)';

    -- =====================================================================
    -- (B) RESET the flagged account: its whole world is torn down.
    -- =====================================================================
    perform public.reset_test_account_world(v_flagged);

    -- (B1) The guarded person is PURGED (delete_person); person + guardianship gone.
    select count(*) into v_rows from public.person where id = v_person;
    assert v_rows = 0,
        '0095 FAILED: the guarded person survived reset — delete_person was not orchestrated';
    select count(*) into v_rows from public.guardianship where account_id = v_flagged;
    assert v_rows = 0,
        '0095 FAILED: the guardianship survived reset — the person purge is incomplete';

    -- (B2) The admin'd Click is DELETED (delete_click); its membership cascaded away.
    select count(*) into v_rows from public.click where id = v_click_admin;
    assert v_rows = 0,
        '0095 FAILED: the admin''d Click survived reset — delete_click was not orchestrated';
    select count(*) into v_rows from public.membership where click_id = v_click_admin;
    assert v_rows = 0,
        '0095 FAILED: the admin''d Click''s membership was not cascaded by delete_click';

    -- (B3) The Click the account merely JOINED is LEFT, not deleted; membership state 'left'.
    select count(*) into v_rows from public.click where id = v_click_member;
    assert v_rows = 1,
        '0095 FAILED: reset deleted a Click the account did not admin — it must only LEAVE it';
    select m.state into v_state
      from public.membership m
     where m.account_id = v_flagged and m.click_id = v_click_member;
    assert v_state = 'left',
        '0095 FAILED: the non-admin membership was not left (state=' || coalesce(v_state::text, '<null>')
        || ') — leave_click was not orchestrated';

    -- (B4) IDEMPOTENT: a second reset of the now-empty flagged account is a no-op success (no raise).
    perform public.reset_test_account_world(v_flagged);

    raise notice 'PASS 0095: reset_test_account_world refuses unflagged, tears down the flagged '
                 'account''s world (delete_person + delete_click + leave_click), and is idempotent';
end $$;

rollback;
```

- [ ] Step 2: Run it, expect FAIL. From the repo root:

```
psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0095_reset_test_account_world.test.sql
```
Expected on the base chain (function/migration not yet merged into the harness's built DB, but the test `\i`-includes them, so it fails instead at the first behavioural assert if the body is wrong) — before A2 exists the `\i` of the function file errors: `psql:.../reset_test_account_world.sql: No such file or directory`, non-zero exit. With a stubbed/empty function it fails at `0095 FAILED: reset_test_account_world did NOT raise for an unflagged ...`.

- [ ] Step 3: Implement — already done in A1 + A2 (`0095` migration and the canonical function). No new code here; this task delivers the test.

- [ ] Step 4: Run, expect PASS.

```
psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0095_reset_test_account_world.test.sql
```
Expected: `NOTICE:  PASS 0095: reset_test_account_world refuses unflagged, tears down ...` and psql exits 0. (In CI, the `SQL tests (supabase/tests)` job runs every `supabase/tests/*.test.sql` as `psql -f` against the one migrated stack; exit 0 = green.)

- [ ] Step 5: Commit.

```
git add supabase/tests/0095_reset_test_account_world.test.sql
git commit -m "test(a-b-rig): reset_test_account_world refuses unflagged + tears down flagged world (0095)"
```

---

### Task A4 (OPTIONAL — build only if an in-app self-reset affordance is ever wanted): `ApiClient.resetTestAccountWorld`
**Home:** the Swift changes land on `feat/a-b-automated-testing` (app code); the EXECUTE-grant widen edits the canonical function file and lands on staging via the schema/functions flow.
**Files:**
- Modify: `ios/MyClick/Backend/ApiTypes.swift` (add `ResetTestAccountWorldParams`, alongside `DeletePersonParams` at ~`1298`)
- Modify: `ios/MyClick/Backend/ApiClient.swift` (add the method near `deletePerson` at ~`638`)
- Modify: `supabase/schema/functions/reset_test_account_world.sql` (widen EXECUTE to `authenticated`)
**Interfaces:**
- Consumes: the `callVoid<P: Encodable & Sendable>(_ name:params:)` helper (`ApiClient.swift:1213`) and the `Params`/`CodingKeys` convention (`ApiTypes.swift:1298`).
- Produces: `func resetTestAccountWorld(accountID: UUID) async throws`.

> NOTE: This is **not required for the rig**. The canonical reset path is the service-role helper `scripts/ab-rig/reset-world.mjs` (Group C), which calls `reset_test_account_world` with the service-role key and needs no app method and no widened grant. The default posture in A2 is `service_role`-only. Build this task **only** if Carl later wants a signed-in test account to reset itself from inside the app; it deliberately widens the grant to `authenticated` (the `is_test_rig` gate remains the real safety boundary).

- [ ] Step 1: Add the params struct to `ApiTypes.swift`:

```swift
struct ResetTestAccountWorldParams: Encodable, Sendable {
    /// The flagged test-rig account whose world is torn down. The RPC RAISES unless
    /// `account.is_test_rig` is TRUE, so this can never touch a real account.
    var accountID: UUID

    enum CodingKeys: String, CodingKey {
        case accountID = "p_account_id"
    }
}
```

- [ ] Step 2: Add the method to `ApiClient.swift`:

```swift
/// A-B automated testing rig ONLY. Tear a flagged test account's world down to nothing by
/// orchestrating delete_person / delete_click / leave_click server-side (migration 0095 + the
/// reset_test_account_world canonical function). The server RAISES unless the account is flagged
/// `is_test_rig`, so a real account can never be reset. A `void` RPC. Normally driven by the
/// service-role reset-world.mjs helper; this method exists only for an in-app self-reset.
func resetTestAccountWorld(accountID: UUID) async throws {
    try await callVoid("reset_test_account_world", params: ResetTestAccountWorldParams(accountID: accountID))
}
```

- [ ] Step 3: Widen the grant in `supabase/schema/functions/reset_test_account_world.sql` (deliberate posture change — replace the grant line):

```sql
revoke execute on function public.reset_test_account_world(uuid) from public, anon;
grant  execute on function public.reset_test_account_world(uuid) to authenticated, service_role;
```

- [ ] Step 4: MANUAL VERIFICATION (thin wrapper; no unit test — the behaviour is proven by A3, the arg/world-builder XCTests belong to Group B). Compile the app target:

```
xcodegen generate
xcodebuild -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build CODE_SIGNING_ALLOWED=NO
```
PASS = build succeeds with `ResetTestAccountWorldParams` and `resetTestAccountWorld(accountID:)` resolving. Then re-run the A3 psql test with the widened grant applied and confirm it still exits 0.

- [ ] Step 5: Commit (two commits, one per home):

```
git add supabase/schema/functions/reset_test_account_world.sql
git commit -m "chore(a-b-rig): widen reset_test_account_world EXECUTE to authenticated for in-app self-reset"
git add ios/MyClick/Backend/ApiTypes.swift ios/MyClick/Backend/ApiClient.swift
git commit -m "feat(a-b-rig): ApiClient.resetTestAccountWorld for optional in-app test-account reset"
```


---


## Group B — App (launch-arg sign-in, world-builder, fixture import, a11y hook, ADR)

> Home for every task in this group: **`feat/a-b-automated-testing`** (the integ-wave branch), per the locked home-routing rule for `ios/MyClick/**`. The one exception is flagged inline: the ADR (Task B9) also owes a copy to `main` under the docs-on-main convention.
>
> NOTE — cross-sim handoff channel (design decision, not dictated by the locked contract): the locked launch-arg set has **no invite-token arg**, so Sim B cannot receive Sim A's invite token at launch. Rather than invent a new flag, A **writes** the invite token + shared-Click id into its own app container at `Documents/ab-rig/handoff/invite.json`, and the Group C orchestrator relays that file into B's container with `xcrun simctl` before it (re)launches B with `-ABBuildWorld`. Fixtures and enrol images are staged the same way (`Documents/ab-rig/...`), so no test biometrics ship inside the app bundle. This is the `ABRigStaging` seam (Task B3) and is called out in the Group C RUNBOOK.
>
> NOTE — `verifyOTP` type is pinned to `.email` verbatim per the locked contract (matching `PasskeyService.signInWithPasskey` step 5). The Group C mint helper's `generateLink` output must verify under `.email`.

---

### Task B1: `AuthService.signInWithTokenHash(_:)`
**Home:** feat/a-b-automated-testing
**Files:**
- Modify: `ios/MyClick/Backend/AuthService.swift` (add one method after `setSession(accessToken:refreshToken:)`, ~line 93)
**Interfaces:**
- Consumes: the private `client: SupabaseClient` already held by `AuthService`; `client.auth.verifyOTP(tokenHash:type:)` — the exact primitive `PasskeyService.swift:242` uses.
- Produces: `func signInWithTokenHash(_ tokenHash: String) async throws -> Session` — establishes the SDK's one persisted, auto-refreshing session from a magic-link hashed token. Consumed by Task B6's entry.

- [ ] Step 1 — MANUAL (this method wraps the Supabase SDK, exactly like every other method in `AuthService`; the type has no unit tests for that reason — a fake `SupabaseClient` is not constructible). The verification is the two-sim smoke in Task B6. Here, verify only that it compiles and matches the `PasskeyService` primitive.
- [ ] Step 2 — Implement:
```swift
/// Exchange a magic-link HASHED token for a real, refreshable Supabase session — the A-B rig's
/// non-interactive sign-in (DEBUG + simulator only; see `ABTestEntry`). The hashed token is minted
/// out-of-band by the rig's service-role helper (`scripts/ab-rig/mint-session.mjs`,
/// `auth.admin.generateLink({type:'magiclink'})`), so no email round-trip and no deep-link callback
/// is needed. This is the SAME `verifyOTP(tokenHash:type:)` primitive the passkey path uses
/// (`PasskeyService.signInWithPasskey` step 5) — it turns a server-minted token into a first-class
/// GoTrue session the SDK persists + refreshes, after which `currentSession()` / every RPC is
/// authenticated. `.email` is the pinned type. Fail-loud: an invalid/expired token throws.
@discardableResult
func signInWithTokenHash(_ tokenHash: String) async throws -> Session {
    try await client.auth.verifyOTP(tokenHash: tokenHash, type: .email)
}
```
- [ ] Step 3 — Build the app target to confirm it compiles:
```
xcodegen generate --project ios && \
xcodebuild -project ios/MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -configuration Debug \
  build CODE_SIGNING_ALLOWED=NO | tail -5
```
PASS = `** BUILD SUCCEEDED **`.
- [ ] Step 4 — Commit:
```
git commit -am "feat(a-b-rig): AuthService.signInWithTokenHash for non-interactive rig sign-in"
```

---

### Task B2: `ABTestConfig` — pure launch-arg parser
**Home:** feat/a-b-automated-testing
**Files:**
- Create: `ios/MyClick/Debug/ABRig/ABTestConfig.swift`
- Test: `ios/MyClickTests/ABRig/ABTestConfigTests.swift`
**Interfaces:**
- Consumes: nothing (pure over an injected `[String]`).
- Produces: `struct ABTestConfig` with `enum Account { case a, b }`, `enum Role { case admin, member }`, and fields `account`, `tokenHash`, `buildWorld: Bool`, `role: Role`, `clickName: String?`, `personName: String?`, `peerEmail: String?`, `importFixture: String?`; plus `static func parse(_ args: [String]) -> ABTestConfig?` and `static func fromLaunchArguments() -> ABTestConfig?`. Consumed by B4, B5, B6.

- [ ] Step 1 — Write the failing test:
```swift
import XCTest
@testable import MyClick

final class ABTestConfigTests: XCTestCase {
    func test_parsesAdminWorldBuild() {
        let c = ABTestConfig.parse([
            "-ABTestAccount", "A", "-ABTestTokenHash", "abc123",
            "-ABBuildWorld", "-ABRole", "admin",
            "-ABClickName", "AB Rig Click", "-ABPersonName", "lauren",
            "-ABPeerEmail", "b@ab.test"])
        XCTAssertEqual(c?.account, .a)
        XCTAssertEqual(c?.tokenHash, "abc123")
        XCTAssertTrue(c?.buildWorld == true)
        XCTAssertEqual(c?.role, .admin)
        XCTAssertEqual(c?.clickName, "AB Rig Click")
        XCTAssertEqual(c?.personName, "lauren")
        XCTAssertEqual(c?.peerEmail, "b@ab.test")
        XCTAssertNil(c?.importFixture)
    }

    func test_parsesMemberImport_noBuildWorld() {
        let c = ABTestConfig.parse([
            "-ABTestAccount", "B", "-ABTestTokenHash", "z9",
            "-ABRole", "member", "-ABImportFixture", "IMG_1844.HEIC"])
        XCTAssertEqual(c?.account, .b)
        XCTAssertEqual(c?.role, .member)
        XCTAssertFalse(c?.buildWorld == true)
        XCTAssertEqual(c?.importFixture, "IMG_1844.HEIC")
    }

    func test_nilWhenNoAccountOrNoTokenHash() {
        XCTAssertNil(ABTestConfig.parse(["-ABRole", "admin"]))                       // no account
        XCTAssertNil(ABTestConfig.parse(["-ABTestAccount", "A"]))                    // no token hash
        XCTAssertNil(ABTestConfig.parse([]))                                         // nothing
    }

    func test_roleDefaultsToMemberWhenAbsent() {
        let c = ABTestConfig.parse(["-ABTestAccount", "A", "-ABTestTokenHash", "t"])
        XCTAssertEqual(c?.role, .member)
    }
}
```
- [ ] Step 2 — Run it, expect FAIL:
```
xcodebuild test -project ios/MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ABTestConfigTests 2>&1 | tail -20
```
Expected: `error: cannot find 'ABTestConfig' in scope` (type does not exist yet).
- [ ] Step 3 — Implement:
```swift
import Foundation

/// The parsed A-B rig launch configuration (DEBUG + simulator only; see `ABTestEntry`,
/// `DeviceEnvironment.isSimulator`). PURE over its `[String]` input so it is fully unit-testable —
/// it reads NO process state itself except in `fromLaunchArguments()`.
///
/// None of the flags end in `Rig` / `Repro` / `Probe`, on purpose: `MyClickApp.debugRigActive` must
/// stay `false` for the A-B path so the real sign-in GATE is NOT suppressed. The rig signs in for
/// real (token-hash) and lets the gate dismiss the honest way, then falls through to the real camera
/// scene — it never mounts a self-contained rig view (contrast every `-…Rig` branch in `rootView`).
struct ABTestConfig: Equatable {
    enum Account: String, Equatable { case a = "A", b = "B" }
    enum Role: String, Equatable { case admin, member }

    let account: Account
    /// The magic-link HASHED token from `scripts/ab-rig/mint-session.mjs`, exchanged by
    /// `AuthService.signInWithTokenHash`.
    let tokenHash: String
    /// `-ABBuildWorld` present → run the on-device world build after sign-in.
    let buildWorld: Bool
    let role: Role
    let clickName: String?
    let personName: String?
    let peerEmail: String?
    /// `-ABImportFixture <name>` → import that bundled/staged fixture through the REAL ModeBImporter.
    let importFixture: String?

    /// Parse from the live process arguments. Returns nil (no rig) when the load-bearing pair
    /// (`-ABTestAccount` + `-ABTestTokenHash`) is absent.
    static func fromLaunchArguments() -> ABTestConfig? {
        parse(ProcessInfo.processInfo.arguments)
    }

    static func parse(_ args: [String]) -> ABTestConfig? {
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let accountRaw = value("-ABTestAccount"),
              let account = Account(rawValue: accountRaw),
              let tokenHash = value("-ABTestTokenHash") else { return nil }
        let role = value("-ABRole").flatMap(Role.init(rawValue:)) ?? .member
        return ABTestConfig(
            account: account,
            tokenHash: tokenHash,
            buildWorld: args.contains("-ABBuildWorld"),
            role: role,
            clickName: value("-ABClickName"),
            personName: value("-ABPersonName"),
            peerEmail: value("-ABPeerEmail"),
            importFixture: value("-ABImportFixture"))
    }
}
```
- [ ] Step 4 — Run, expect PASS: same command as Step 2 → `Test Suite 'ABTestConfigTests' passed`, 4 tests, 0 failures.
- [ ] Step 5 — Commit:
```
git commit -am "feat(a-b-rig): ABTestConfig pure launch-arg parser + tests"
```

---

### Task B3: `ABRigStaging` — Documents staging + A→B handoff
**Home:** feat/a-b-automated-testing
**Files:**
- Create: `ios/MyClick/Debug/ABRig/ABRigStaging.swift`
- Test: `ios/MyClickTests/ABRig/ABRigStagingTests.swift`
**Interfaces:**
- Consumes: `FileManager`.
- Produces: `struct ABRigStaging` with an injectable `baseDirectory: URL` (defaults to `Documents/ab-rig`); `func fixtureURL(_ name: String) -> URL`; `func enrolImageURL(personName: String) -> URL`; `struct Handoff: Codable { let inviteToken: String; let clickID: UUID }`; `func writeHandoff(_:) throws`; `func readHandoff() -> Handoff?`. Consumed by B4 (write on admin, read on member) and B5 (fixture path).

- [ ] Step 1 — Write the failing test:
```swift
import XCTest
@testable import MyClick

final class ABRigStagingTests: XCTestCase {
    func test_handoffRoundTrips() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("abrig-\(UUID().uuidString)")
        let staging = ABRigStaging(baseDirectory: base)
        let id = UUID()
        try staging.writeHandoff(.init(inviteToken: "tok-42", clickID: id))
        let back = staging.readHandoff()
        XCTAssertEqual(back?.inviteToken, "tok-42")
        XCTAssertEqual(back?.clickID, id)
    }

    func test_readHandoffNilWhenAbsent() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("abrig-\(UUID().uuidString)")
        XCTAssertNil(ABRigStaging(baseDirectory: base).readHandoff())
    }

    func test_fixtureAndEnrolURLsUnderBase() {
        let base = URL(fileURLWithPath: "/tmp/abrig-fixed")
        let s = ABRigStaging(baseDirectory: base)
        XCTAssertEqual(s.fixtureURL("a.jpg").path, "/tmp/abrig-fixed/fixtures/a.jpg")
        XCTAssertEqual(s.enrolImageURL(personName: "lauren").path, "/tmp/abrig-fixed/enrol/lauren.jpg")
    }
}
```
- [ ] Step 2 — Run it, expect FAIL:
```
xcodebuild test -project ios/MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ABRigStagingTests 2>&1 | tail -20
```
Expected: `cannot find 'ABRigStaging' in scope`.
- [ ] Step 3 — Implement:
```swift
import Foundation

/// The A-B rig's on-device staging area, under the app's Documents container so the Group C
/// orchestrator can push fixtures / enrol images in and read the A→B handoff out with `xcrun simctl`
/// (no test biometrics ever ship in the app bundle; see the group NOTE). DEBUG + simulator only.
///
/// Layout (relative to `baseDirectory`, default `Documents/ab-rig`):
///   fixtures/<name>          — a Mode-B import fixture image (Task B5)
///   enrol/<PersonName>.jpg   — the face image the admin enrols person P from (Task B4)
///   handoff/invite.json      — { inviteToken, clickID } written by A, relayed to B by the orchestrator
struct ABRigStaging {
    let baseDirectory: URL

    init(baseDirectory: URL = ABRigStaging.defaultBase) {
        self.baseDirectory = baseDirectory
    }

    static var defaultBase: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ab-rig", isDirectory: true)
    }

    func fixtureURL(_ name: String) -> URL {
        baseDirectory.appendingPathComponent("fixtures", isDirectory: true).appendingPathComponent(name)
    }

    func enrolImageURL(personName: String) -> URL {
        baseDirectory.appendingPathComponent("enrol", isDirectory: true)
            .appendingPathComponent("\(personName).jpg")
    }

    struct Handoff: Codable, Equatable {
        let inviteToken: String
        let clickID: UUID
    }

    private var handoffURL: URL {
        baseDirectory.appendingPathComponent("handoff", isDirectory: true)
            .appendingPathComponent("invite.json")
    }

    func writeHandoff(_ handoff: Handoff) throws {
        try FileManager.default.createDirectory(
            at: handoffURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(handoff).write(to: handoffURL, options: .atomic)
    }

    func readHandoff() -> Handoff? {
        guard let data = try? Data(contentsOf: handoffURL) else { return nil }
        return try? JSONDecoder().decode(Handoff.self, from: data)
    }
}
```
- [ ] Step 4 — Run, expect PASS: same command as Step 2 → 3 tests passed.
- [ ] Step 5 — Commit:
```
git commit -am "feat(a-b-rig): ABRigStaging Documents staging + A→B handoff + tests"
```

---

### Task B4: `ABWorldBuilder` — on-device, role-scoped, convergent world build
**Home:** feat/a-b-automated-testing
**Files:**
- Create: `ios/MyClick/Debug/ABRig/ABWorldBuilder.swift`
- Test: `ios/MyClickTests/ABRig/ABAdminReconcileTests.swift`
**Interfaces:**
- Consumes (all verified real seams):
  - `AccountProvisioner.createClickEstablishingGroupKey(name:category:accountID:purposes:) async throws -> UUID` (`AccountProvisioner.swift:594`; non-family auto-enables streaming, which the lighttable/publish flow needs).
  - `EnrolmentBackendWriter.write(person:accountID:modelVersion:) async throws -> Result` (`EnrolmentBackendWriter.swift:268`; opts P into the account's FAMILY Click).
  - Cross-Click opt-in crypto seams on `CryptoCore` used by the real `OptInChildModel` (`OptInChildModel.swift:247`): `heldGroupKeyVersion(forClick:)`, `recoverOwnedContentKey(personID:fromFamilyClick:)`, `wrapRecoveredContentKey(personID:contentKey:intoGroupKeyVersion:)`, then `ApiClient.optInPerson(clickID:personID:consentRef:)` (`ApiClient.swift`). Under migration 0053 the opt-in lands APPROVED on write — no separate approve call.
  - `ApiClient.createInvite(clickID:expiry:inviterNameCiphertextBase64:) async throws -> String` (`ApiClient.swift:229`).
  - `ApiClient.joinClick(inviteToken:) async throws -> UUID` (`ApiClient.swift:288`), `requestCapture(clickID:)` (`:318`), `approveCapture(clickID:accountID:)` (`:325`), `listPendingMembers(clickID:)` (`:459`), `admitMember(clickID:accountID:)` (`:468`), `listClickMembers(clickID:)` (`:282`).
  - `CryptoCore.distributeCurrentGroupKey(toNewMember:inClick:) async throws` via `GroupKeyDistributing` (`PendingMembersModel.swift:12`).
  - `ClickMemberRow.captureRequestState` / `.canCapture` / `.accountID` (`ApiTypes.swift:594`), `PendingMemberRow.accountID`, `MyClickRow` (`ApiTypes.swift:667`) for the local Click stamp cross-check.
  - `ABTestConfig` (B2), `ABRigStaging` (B3), `Backend.embedderModelVersion`, `MobileFaceNetEmbedder.shared`, `EnrolledPerson` / `QualityCapture` / `Embedding` (RecognitionKit).
- Produces: `enum ABMembershipReconcile` with `static func admin(clickID:seam:distributor:) async throws` and the seam protocol `ABMembershipSeam` (`ApiClient` conforms); `@MainActor struct ABWorldBuilder { func run(_ config: ABTestConfig, accountID: UUID) async }`. Consumed by B6.

- [ ] Step 1 — Write the failing test (the idempotency-critical, crypto-free core: the admin membership reconcile — admit every pending member key-first, then approve every outstanding capture request, and do nothing on a settled world):
```swift
import XCTest
@testable import MyClick

private final class FakeMembershipSeam: ABMembershipSeam, @unchecked Sendable {
    var pending: [PendingMemberRow]
    var members: [ClickMemberRow]
    private(set) var admitted: [UUID] = []
    private(set) var approvedCapture: [UUID] = []
    init(pending: [PendingMemberRow], members: [ClickMemberRow]) {
        self.pending = pending; self.members = members
    }
    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow] { pending }
    func admitMember(clickID: UUID, accountID: UUID) async throws {
        admitted.append(accountID); pending.removeAll { $0.accountID == accountID }
    }
    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow] { members }
    func approveCapture(clickID: UUID, accountID: UUID) async throws { approvedCapture.append(accountID) }
}

private final class FakeDistributor: GroupKeyDistributing, @unchecked Sendable {
    private(set) var distributed: [UUID] = []
    func distributeCurrentGroupKey(toNewMember newMemberID: UUID, inClick clickID: UUID) async throws {
        distributed.append(newMemberID)
    }
}

final class ABAdminReconcileTests: XCTestCase {
    func test_admitsPendingKeyFirst_thenApprovesRequestedCapture() async throws {
        let click = UUID(), b = UUID()
        let seam = FakeMembershipSeam(
            pending: [PendingMemberRow(accountID: b, joinedAt: Date())],
            members: [ClickMemberRow(accountID: b, isAdmin: false, canCapture: false,
                                     captureRequestState: .requested)])   // uses the row's defaulted init
        let dist = FakeDistributor()
        try await ABMembershipReconcile.admin(clickID: click, seam: seam, distributor: dist)
        XCTAssertEqual(dist.distributed, [b], "group key must be distributed before admit")
        XCTAssertEqual(seam.admitted, [b])
        XCTAssertEqual(seam.approvedCapture, [b])
    }

    func test_settledWorld_isANoOp() async throws {
        let click = UUID(), b = UUID()
        let seam = FakeMembershipSeam(
            pending: [],
            members: [ClickMemberRow(accountID: b, isAdmin: false, canCapture: true,
                                     captureRequestState: .approved)])
        let dist = FakeDistributor()
        try await ABMembershipReconcile.admin(clickID: click, seam: seam, distributor: dist)
        XCTAssertTrue(dist.distributed.isEmpty)
        XCTAssertTrue(seam.admitted.isEmpty)
        XCTAssertTrue(seam.approvedCapture.isEmpty)
    }
}
```
> NOTE: confirm `ClickMemberRow`'s init exposes `captureRequestState:` (it is a defaulted memberwise field, `ApiTypes.swift:594`). If the synthesized init is not accessible from the test target, add a small DEBUG test-only factory on `ClickMemberRow` rather than widening production init surface.
- [ ] Step 2 — Run it, expect FAIL:
```
xcodebuild test -project ios/MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ABAdminReconcileTests 2>&1 | tail -20
```
Expected: `cannot find 'ABMembershipReconcile' in scope`.
- [ ] Step 3 — Implement `ABWorldBuilder.swift`. The membership reconcile is the tested core; the enrol-P + opt-in + invite orchestration is real-crypto (verified in Step 4b, MANUAL):
```swift
import Foundation
import RecognitionKit
import os

/// The narrow membership-admin surface the admin reconcile drives (all four methods already exist on
/// `ApiClient`). Named so the reconcile is unit-testable with a fake.
protocol ABMembershipSeam: Sendable {
    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow]
    func admitMember(clickID: UUID, accountID: UUID) async throws
    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow]
    func approveCapture(clickID: UUID, accountID: UUID) async throws
}
extension ApiClient: ABMembershipSeam {}

/// The crypto-free, convergent admin membership reconcile — the idempotency-critical core, unit-tested.
enum ABMembershipReconcile {
    /// Admit every pending member KEY-FIRST (distribute the current group key, then flip active — the
    /// PROTOCOL §6.2 order `PendingMembersModel.admit` enforces), then approve every member whose
    /// capture request is still outstanding. Idempotent: a settled world lists nobody pending and no
    /// `.requested` member, so nothing is called. Convergent across the two-sided grant — the
    /// orchestrator re-runs the sim's world build (relaunch with `-ABBuildWorld`) after the peer acts.
    static func admin(clickID: UUID, seam: ABMembershipSeam, distributor: GroupKeyDistributing) async throws {
        for pending in try await seam.listPendingMembers(clickID: clickID) {
            try await distributor.distributeCurrentGroupKey(toNewMember: pending.accountID, inClick: clickID)
            try await seam.admitMember(clickID: clickID, accountID: pending.accountID)
        }
        for member in try await seam.listClickMembers(clickID: clickID)
        where member.captureRequestState == .requested && !member.canCapture {
            try await seam.approveCapture(clickID: clickID, accountID: member.accountID)
        }
    }
}

/// Builds the shared-Click + enrolled-P + granted-capture world ON DEVICE, idempotently and
/// convergently, role-scoped by `-ABRole`. It runs the REAL RPCs / crypto (that is WHY the world
/// builds on device — `enrol_person` and the group-key distribution need this account's identity key,
/// which on the sim is the runtime-gated software fallback). DEBUG + simulator only.
@MainActor
struct ABWorldBuilder {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABWorldBuilder")
    private let staging = ABRigStaging()

    func run(_ config: ABTestConfig, accountID: UUID) async {
        do {
            switch config.role {
            case .admin:  try await buildAdminWorld(config, accountID: accountID)
            case .member: try await buildMemberWorld(config, accountID: accountID)
            }
        } catch {
            Self.log.fault("ABWorldBuilder failed (role=\(config.role.rawValue, privacy: .public)): \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: admin

    private func buildAdminWorld(_ config: ABTestConfig, accountID: UUID) async throws {
        let clickName = config.clickName ?? "AB Shared"
        // 1. Ensure the shared PEER Click (family Clicks cannot stream/share; a peer target is what
        //    lets P's content key be group-wrapped for the member to inherit). Idempotent via a local
        //    stamp keyed by (account, name); the per-run world reset keeps the create path clean.
        let clickID = try await ensureSharedClick(name: clickName, accountID: accountID)

        // 2. Enrol person P (from the staged enrol image) into the FAMILY Click, then opt P into the
        //    shared Click (real cross-Click content-key re-wrap). Idempotent: enrol_person is
        //    idempotent on the client-owned person id; the opt-in wrap + optInPerson both upsert.
        if let personName = config.personName {
            try await ensureEnrolledAndShared(personName: personName, sharedClickID: clickID, accountID: accountID)
        }

        // 3. Ensure a durable invite for the shared Click and publish it for the orchestrator to relay
        //    to Sim B (there is no invite-token launch arg — see the group NOTE).
        let token = try await Backend.api.createInvite(clickID: clickID, expiry: nil, inviterNameCiphertextBase64: nil)
        try staging.writeHandoff(.init(inviteToken: token, clickID: clickID))

        // 4. Reconcile memberships: admit anyone the peer sim has queued, then approve any outstanding
        //    capture request. No-op on the first run (nobody pending yet); converges on re-run.
        try await ABMembershipReconcile.admin(clickID: clickID, seam: Backend.api, distributor: Backend.crypto)
    }

    /// Create-or-reuse the shared peer Click. The stamp (UserDefaults, DEBUG rig key) is the idempotency
    /// bridge within a run; `createClickEstablishingGroupKey` mints the Click + group-key v1 held by self
    /// AND (non-family) enables streaming for the publish flow.
    private func ensureSharedClick(name: String, accountID: UUID) async throws -> UUID {
        let key = "ab-rig.sharedClick.\(accountID.uuidString).\(name)"
        if let raw = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: raw),
           try await Backend.api.listMyClicks().contains(where: { $0.clickID == id && $0.isAdmin }) {
            return id
        }
        let id = try await Backend.provisioner.createClickEstablishingGroupKey(
            name: name, category: .peer, accountID: accountID, purposes: [])
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    /// Enrol P from the staged image (real detect→align→embed on device), write via the real
    /// `EnrolmentBackendWriter` (opts P into the family Click), then re-wrap P's content key under the
    /// shared Click's group key and opt in — the same steps `OptInChildModel.optInSelectedChild` runs.
    private func ensureEnrolledAndShared(personName: String, sharedClickID: UUID, accountID: UUID) async throws {
        let personID = stampedPersonID(personName: personName, accountID: accountID)
        // Embed P on device (fail-loud if the staged image has no usable face).
        try MobileFaceNetEmbedder.shared.prepare()
        guard let cg = ImageCodec.decode(try Data(contentsOf: staging.enrolImageURL(personName: personName))),
              let faceCrop = try ABFaceExtract.largestAlignedFace(in: cg) else {
            throw ABWorldError.noFaceInEnrolImage(personName)
        }
        let embedding = try FaceEmbedder().embed(face: faceCrop)
        let capture = QualityCapture(id: UUID(), pose: "straight", embedding: embedding,
                                     score: -1, yaw: 0, pitch: 0, capturedAt: Date(),
                                     variant: nil, occludesEyes: false, isCorrection: false)
        let person = EnrolledPerson(id: personID, name: personName, captures: [capture])
        _ = try await Backend.enrolmentWriter.write(person: person, accountID: accountID,
                                                    modelVersion: Backend.embedderModelVersion)
        // Opt P into the shared Click (idempotent upserts; 0053 lands it approved).
        guard let targetVersion = try await Backend.crypto.heldGroupKeyVersion(forClick: sharedClickID),
              let familyClickID = AppSettings.storedHomeClickID(forAccount: accountID) else {
            throw ABWorldError.optInPrereqMissing(sharedClickID)
        }
        let contentKey = try await Backend.crypto.recoverOwnedContentKey(personID: personID, fromFamilyClick: familyClickID)
        try await Backend.crypto.wrapRecoveredContentKey(personID: personID, contentKey: contentKey, intoGroupKeyVersion: targetVersion)
        try await Backend.api.optInPerson(clickID: sharedClickID, personID: personID, consentRef: nil)
    }

    private func stampedPersonID(personName: String, accountID: UUID) -> UUID {
        let key = "ab-rig.personID.\(accountID.uuidString).\(personName)"
        if let raw = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: raw) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    // MARK: member

    private func buildMemberWorld(_ config: ABTestConfig, accountID: UUID) async throws {
        // Join the shared Click from the relayed handoff (no invite-token launch arg — see group NOTE).
        guard let handoff = staging.readHandoff() else {
            Self.log.error("ABWorldBuilder member: no relayed invite handoff yet — nothing to join")
            return
        }
        _ = try await Backend.api.joinClick(inviteToken: handoff.inviteToken)   // idempotent: returns the existing membership
        // Once ADMITTED (the peer sim's next admin reconcile), self appears in list_click_members. Request
        // the photographer role if we are an active member and haven't already. Converges on re-run.
        if let me = try await Backend.api.listClickMembers(clickID: handoff.clickID)
            .first(where: { $0.accountID == accountID }),
           !me.canCapture, me.captureRequestState == .none {
            try await Backend.api.requestCapture(clickID: handoff.clickID)
        }
    }

    enum ABWorldError: Error { case noFaceInEnrolImage(String), optInPrereqMissing(UUID) }
}
```
> NOTE: `ABFaceExtract.largestAlignedFace(in:)` and `ImageCodec.decode` — reuse the existing detect+align helpers the enrolment/shutter path already uses (`FaceDetector` + `FaceAlignment` in RecognitionKit, and the app's `ImageCodec`). If no single-call helper exists, add a thin DEBUG-only `ABFaceExtract` in this same file that composes `FaceDetector().detect` → `FaceAlignment` → largest box; do not re-implement detection. `QualityCapture`'s init field list is taken from `QualityCapture.swift` — confirm the exact label set (`isCorrection` etc.) at implementation and match it verbatim.
- [ ] Step 4a — Run the unit test, expect PASS: the Step-2 command → `ABAdminReconcileTests` passed, 2 tests.
- [ ] Step 4b — MANUAL (the real-crypto enrol/opt-in/join path needs the Enclave software fallback + the model — not unit-testable). This is exercised end-to-end by the two-sim run in Task B6 / the Group C `recognition.json` sequence; the PASS signal there is that Sim B recognises P (a `lighttable.marker.subject.*` label equals P's name after import) using a Click **A** enrolled — the cross-account thesis.
- [ ] Step 5 — Commit:
```
git commit -am "feat(a-b-rig): ABWorldBuilder on-device convergent world build + admin-reconcile tests"
```

---

### Task B5: `-ABImportFixture` through the real `ModeBImporter`
**Home:** feat/a-b-automated-testing
**Files:**
- Create: `ios/MyClick/Debug/ABRig/ABFixtureImporter.swift`
- Test: `ios/MyClickTests/ABRig/ABFixtureImporterTests.swift`
**Interfaces:**
- Consumes: `ViewfinderModel.importImages(_ images: [CGImage], onProgress:onTick:) async -> ModeBImporter.Result` (`ViewfinderModel.swift:2667`/`ModeBImporter.swift:301` overload — the REAL importer, real recognise+obscure+seal); `ABRigStaging.fixtureURL(_:)` (B3); `ABTestConfig.importFixture` (B2); `ImageCodec.decode`.
- Produces: `@MainActor enum ABFixtureImporter { static func decodeFixture(at url: URL) -> CGImage?; static func run(_ config: ABTestConfig, viewfinder: ViewfinderModel, staging: ABRigStaging) async }`. Consumed by B6.

- [ ] Step 1 — Write the failing test (the decodable-fixture resolution is the unit-testable seam; the full import needs the pocket/model and is MANUAL):
```swift
import XCTest
import UIKit
@testable import MyClick

final class ABFixtureImporterTests: XCTestCase {
    func test_decodeFixture_returnsImageForValidJPEG() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jpg")
        let img = UIGraphicsImageRenderer(size: .init(width: 8, height: 8)).image { _ in }
        try img.jpegData(compressionQuality: 1)!.write(to: url)
        XCTAssertNotNil(ABFixtureImporter.decodeFixture(at: url))
    }

    func test_decodeFixture_nilForMissingFile() {
        XCTAssertNil(ABFixtureImporter.decodeFixture(
            at: FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID()).jpg")))
    }
}
```
- [ ] Step 2 — Run it, expect FAIL:
```
xcodebuild test -project ios/MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ABFixtureImporterTests 2>&1 | tail -20
```
Expected: `cannot find 'ABFixtureImporter' in scope`.
- [ ] Step 3 — Implement:
```swift
import Foundation
import CoreGraphics
import os

/// Feeds a staged Mode-B fixture image through the REAL import path (`ViewfinderModel.importImages` →
/// `ModeBImporter`: recognise at still fidelity → obscure → seal into the encrypted pocket → append to
/// the Light Table). DEBUG + simulator only. No shortcut recogniser, no fake pocket — the same
/// collaborators a shutter/import in production uses, so the A-B run asserts real behaviour.
@MainActor
enum ABFixtureImporter {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABFixtureImporter")

    static func decodeFixture(at url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return ImageCodec.decode(data)
    }

    static func run(_ config: ABTestConfig, viewfinder: ViewfinderModel, staging: ABRigStaging = ABRigStaging()) async {
        guard let name = config.importFixture else { return }
        guard let cg = decodeFixture(at: staging.fixtureURL(name)) else {
            log.fault("ABFixtureImporter: could not decode staged fixture \(name, privacy: .public)")
            return
        }
        let result = await viewfinder.importImages([cg])
        if case .blocked(let reason) = result {
            log.fault("ABFixtureImporter: import blocked — \(reason, privacy: .public)")
        }
    }
}
```
> NOTE: `ImageCodec.decode(Data) -> CGImage?` is the app's existing decoder used by the pocket/import path; confirm the exact symbol at implementation and match it (it is the same one `ModeBImporter`/pocket use).
- [ ] Step 4 — Run, expect PASS: same command as Step 2 → 2 tests passed. (The end-to-end import — pocket + model — is MANUAL, exercised by the Group C `recognition.json` / `lighttable.json` sequences in B6's two-sim run.)
- [ ] Step 5 — Commit:
```
git commit -am "feat(a-b-rig): ABFixtureImporter drives real ModeBImporter from a staged fixture"
```

---

### Task B6: `ABTestEntry` — wire sign-in + world build + import into `MyClickApp`
**Home:** feat/a-b-automated-testing
**Files:**
- Create: `ios/MyClick/Debug/ABRig/ABTestEntry.swift`
- Modify: `ios/MyClick/MyClickApp.swift` (two insertions inside the launch `.task`, ~lines 590–629)
**Interfaces:**
- Consumes: `ABTestConfig` (B2), `AuthService.signInWithTokenHash` (B1), `AuthSessionModel.refreshAndProvision()` / `.accountID` (`AuthSessionModel.swift`), `ABWorldBuilder` (B4), `ABFixtureImporter` (B5), `DeviceEnvironment.isSimulator` (`DeviceEnvironment.swift:17`), `Backend.auth`.
- Produces: `enum ABTestEntry { static func signInIfPresent(_ config: ABTestConfig, session: AuthSessionModel) async; @MainActor static func runPostProvision(_ config: ABTestConfig, viewfinder: ViewfinderModel) async }`.

- [ ] Step 1 — MANUAL (this is a launch-arg entry into the real app scene; there is no honest unit test for "the app signs in from a token hash and reaches the camera scene" — it needs the SDK, the Enclave software fallback, and the sim). The verification is the two-sim smoke in Steps 3b–4. Do NOT fake a unit test for it.
- [ ] Step 2 — Implement `ABTestEntry.swift`:
```swift
import Foundation
import os

/// The A-B rig's launch entry. DEBUG + simulator only, and deliberately NOT a `rootView` rig branch:
/// it signs in FOR REAL (token hash), lets `refreshAndProvision` dismiss the sign-in gate the honest
/// way, and falls through to the real camera scene (`mainScene`). None of the flags end in
/// Rig/Repro/Probe, so `MyClickApp.debugRigActive` stays false and the gate is NOT suppressed.
enum ABTestEntry {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABTestEntry")

    /// Establish the SDK session from the minted token hash, BEFORE `beginLaunchGate` reads it — so the
    /// launch gate opens as `.restoring` over a real session and `refreshAndProvision` dismisses it.
    /// Fail-loud-logged; a failure leaves no session and the gate falls to its normal signed-out state.
    static func signInIfPresent(_ config: ABTestConfig, session: AuthSessionModel) async {
        do {
            _ = try await Backend.auth.signInWithTokenHash(config.tokenHash)
        } catch {
            log.fault("ABTestEntry sign-in failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// After the launch provision has run (account provisioned, crypto bootstrapped, roster refreshed,
    /// pocket open), do the role's world build and/or fixture import. Runs on the main actor.
    @MainActor
    static func runPostProvision(_ config: ABTestConfig, viewfinder: ViewfinderModel, session: AuthSessionModel) async {
        guard let accountID = session.accountID else {
            log.fault("ABTestEntry post-provision: no accountID after provision — cannot build world")
            return
        }
        if config.buildWorld {
            await ABWorldBuilder().run(config, accountID: accountID)
        }
        if config.importFixture != nil {
            await ABFixtureImporter.run(config, viewfinder: viewfinder)
        }
    }
}
```
- [ ] Step 3a — Edit `MyClickApp.swift`. Insertion 1 — inside the launch `.task`'s `do`, immediately BEFORE `await session.beginLaunchGate()` (`MyClickApp.swift:614`):
```swift
#if DEBUG
// A-B automated-testing rig (sim only): sign in from the minted token hash BEFORE the launch gate
// reads the session, so the gate opens as `.restoring` and provisioning dismisses it the real way.
if DeviceEnvironment.isSimulator, let abConfig = ABTestConfig.fromLaunchArguments() {
    await ABTestEntry.signInIfPresent(abConfig, session: session)
}
#endif
await session.beginLaunchGate()
```
Insertion 2 — after the cold-launch provision + roster refresh, immediately AFTER `await viewfinder.refreshRoster()` (`MyClickApp.swift:629`):
```swift
#if DEBUG
// A-B rig: the account is provisioned + crypto bootstrapped + roster refreshed; now do the role's
// on-device world build and/or the fixture import through the real pipelines.
if DeviceEnvironment.isSimulator, let abConfig = ABTestConfig.fromLaunchArguments() {
    await ABTestEntry.runPostProvision(abConfig, viewfinder: viewfinder, session: session)
}
#endif
```
- [ ] Step 3b — Build + install the DEBUG app on a booted iPhone 17 Pro sim:
```
xcodegen generate --project ios && \
xcodebuild -project ios/MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -configuration Debug \
  -derivedDataPath /tmp/ab-dd build CODE_SIGNING_ALLOWED=NO | tail -3
xcrun simctl install booted /tmp/ab-dd/Build/Products/Debug-iphonesimulator/MyClick.app
```
PASS = `** BUILD SUCCEEDED **` and install returns 0.
- [ ] Step 4 — MANUAL two-sim smoke (the real verification). Mint a token for account A (`node scripts/ab-rig/mint-session.mjs a@ab.test`, Group C), then launch with the rig flags (`<bundleid>` is `camera.myclick.ios.dev`):
```
xcrun simctl launch --console-pty booted camera.myclick.ios.dev \
  -ABTestAccount A -ABTestTokenHash <hash> -ABBuildWorld -ABRole admin \
  -ABClickName "AB Rig Click" -ABPersonName lauren -ABPeerEmail b@ab.test
```
PASS observations, in order: (1) the sign-in gate appears then dismisses WITHOUT any tap (real provision); (2) the app lands on the real camera scene (`mainScene`), not a rig view; (3) the console shows no `ABTestEntry`/`ABWorldBuilder` `fault`; (4) `Documents/ab-rig/handoff/invite.json` exists in the container (`xcrun simctl get_app_container booted camera.myclick.ios.dev data`). FAIL = any `fault` line, a stuck gate, or a missing handoff file.
- [ ] Step 5 — Commit:
```
git commit -am "feat(a-b-rig): ABTestEntry wired into MyClickApp launch — sim sign-in, world build, import"
```

---

### Task B7: recognised-subject a11y hook on the Light Table review surface
**Home:** feat/a-b-automated-testing
**Files:**
- Modify: `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift` (the `markerLayer(fit:)` `ForEach(displayFaces)`, ~lines 1384–1413; add a helper next to `caption(for:)`, ~line 1823)
**Interfaces:**
- Consumes: `ReviewFace` (`.source`, `.isMatch`, `.name` — `ReviewModel.swift:17`), `displayFaces`, `displayRect(_:imageSize:fit:)`. The clean marker name mirrors `caption(for:)` / `RecognitionMarkerCaption` (`LightTableFrame.swift:189`).
- Produces: a per-face, always-present (independent of `session.showMarkers`) accessibility element `accessibilityIdentifier("lighttable.marker.subject.<faceIndex>")` with `accessibilityLabel` = the recognised person name, or `"stranger"`.

> This is the ONLY marker id to add. The kept/obscured provenance counts (`lighttable.provenance.pill` / `lt-band-provenance-label`, read only after `enableProvenance`) and the index/total chip (`lt-band-status-chip`) already exist (`ProvenanceChrome.swift:175`, `LightTableControlBand.swift:225`/`:117`) — DO NOT rebuild them.

- [ ] Step 1 — MANUAL (a per-face SwiftUI `accessibilityIdentifier`/`Label` on a marker overlay is not meaningfully assertable in XCTest without a hosted UI; the harness reads it live via the Simulator MCP a11y tree in the Group C sequences). Do not fake a unit test.
- [ ] Step 2 — Implement. Change the `ForEach(displayFaces)` to enumerate, and attach an always-present zero-cost a11y element per face (DEBUG-gated so production VoiceOver is untouched). Add inside the `if !face.isRemoved { ... }` block, after the existing `let r = displayRect(...)`:
```swift
#if DEBUG
// A-B rig read hook: expose each face's recognised subject as a stable a11y element, ALWAYS present
// (independent of the Face-Markers stroke toggle) so the driver can read the recognised/stranger
// verdict off the tree. Label mirrors caption(for:)'s name logic; "stranger" for a non-match.
Color.clear
    .frame(width: r.width, height: r.height)
    .position(x: r.midX, y: r.midY)
    .accessibilityElement()
    .accessibilityIdentifier("lighttable.marker.subject.\(index)")
    .accessibilityLabel(markerSubjectLabel(for: face))
    .allowsHitTesting(false)
#endif
```
Change the loop header from `ForEach(displayFaces) { face in` to:
```swift
ForEach(Array(displayFaces.enumerated()), id: \.element.id) { index, face in
```
Add the helper beside `caption(for:)`:
```swift
#if DEBUG
/// A-B rig: the CLEAN recognised-subject label for a face's a11y element — the person name for a
/// kept, detected, matched face (the same predicate `caption(for:)` uses for its base name), or
/// "stranger" for everything else (obscured / manual / head fallback). No dev score suffix.
private func markerSubjectLabel(for face: ReviewFace) -> String {
    (face.source == .detected && face.isMatch && !face.name.isEmpty) ? face.name : "stranger"
}
#endif
```
- [ ] Step 3 — Build to confirm it compiles (command as Task B1 Step 3). PASS = `** BUILD SUCCEEDED **`.
- [ ] Step 4 — MANUAL a11y read on the sim: after a rig import that includes P, open the Light Table loupe and dump the tree — the recognised face carries `lighttable.marker.subject.<n>` with label equal to P's name; a stranger face carries label `stranger`:
```
xcrun simctl ui booted accessibility  # or the Simulator-MCP ui_describe_all / read_page in the RUNBOOK
```
PASS = at least one `lighttable.marker.subject.*` element whose label is the enrolled person's name, and stranger faces labelled `stranger`.
- [ ] Step 5 — Commit:
```
git commit -am "feat(a-b-rig): expose lighttable.marker.subject.<i> a11y hook on the review surface"
```

---

### Task B8: optional DEBUG shred event on `EncryptedPocketStore`
**Home:** feat/a-b-automated-testing
**Files:**
- Modify: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` (add a DEBUG static hook; fire it at the end of `shred(_:)`, ~line 259)
- Test: `ios/MyClickTests/Pocket/PocketShredEventTests.swift`
**Interfaces:**
- Consumes: existing `shred(_ id: UUID) throws` and its `EncryptedPocketStore(directory:keyProvider:)` init (`EncryptedPocketStore.swift:33`; tests already build it with `InMemoryStoreKeyProvider` — `ViewfinderModelTests.swift:125`).
- Produces: `static var debugOnShred: (@Sendable (UUID) -> Void)?` (DEBUG only), invoked with the id after a successful shred. Enables Group C's positive, id-based shred assertion (in addition to its pocket-absence check).

- [ ] Step 1 — Write the failing test:
```swift
import XCTest
@testable import MyClick

final class PocketShredEventTests: XCTestCase {
    func test_shredFiresDebugEventWithID() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        let id = try store.putUndecided(original: Self.tinyImage())   // seed one item

        var fired: UUID?
        EncryptedPocketStore.debugOnShred = { fired = $0 }
        defer { EncryptedPocketStore.debugOnShred = nil }

        try store.shred(id)
        XCTAssertEqual(fired, id)
    }

    private static func tinyImage() -> CGImage {
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }
}
```
> NOTE: confirm the exact seed API (`putUndecided(original:)` or the current name) against `EncryptedPocketStore`; use whatever the existing pocket tests (`ios/MyClickTests/Pocket/*`) already call to insert one item.
- [ ] Step 2 — Run it, expect FAIL:
```
xcodebuild test -project ios/MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/PocketShredEventTests 2>&1 | tail -20
```
Expected: `type 'EncryptedPocketStore' has no member 'debugOnShred'`.
- [ ] Step 3 — Implement. Add the hook near the top of the class:
```swift
#if DEBUG
/// A-B rig positive shred assertion (ADR-0008): fired with the id AFTER a successful crypto-shred, so
/// the driver can assert an id-based shred happened, not only that the pocket no longer lists it.
/// DEBUG only; nil in production. `nonisolated(unsafe)` — a single test/rig writer, never concurrent.
nonisolated(unsafe) static var debugOnShred: (@Sendable (UUID) -> Void)?
#endif
```
At the very end of `shred(_:)`, after the blob-deletion loop:
```swift
#if DEBUG
Self.debugOnShred?(id)
#endif
```
- [ ] Step 4 — Run, expect PASS: same command as Step 2 → `PocketShredEventTests` passed, 1 test.
- [ ] Step 5 — Commit:
```
git commit -am "feat(a-b-rig): DEBUG shred event on EncryptedPocketStore for id-based shred asserts"
```

---

### Task B9: ADR — the sim-gated A-B test-auth path
**Home:** feat/a-b-automated-testing (ADR text) — see NOTE below re: `main`
**Files:**
- Create: `docs/adr/0052-sim-gated-ab-test-auth-and-on-device-world-build.md`
**Interfaces:**
- Consumes: nothing (documentation). Records the decisions Tasks B1–B8 embody.
- Produces: the accepted ADR. `0052` is the next free number on `origin/main` (which tops at `0051`; `0004` is already taken — "transient-in-memory-capture-quality-snapshot"). The "ADR-0004 lineage" phrase in the brief refers to the build-config / dev-surface family (ADR-0047 "developer-section ships in production", the `DeviceEnvironment` runtime sim-gate); this ADR extends it to a non-interactive, sim-only test-auth path.

> NOTE (docs-on-main tension): CLAUDE.md routes ADRs direct to `main` + the Library. Group B's home is the feature branch, so the ADR text lands here with the feature; the same file must ALSO be committed to `main` (via a worktree off `main`) and registered in `docs/library/library.json` + `python3 scripts/build-library.py` when the wave merges. Do not leave it feature-branch-only.

- [ ] Step 1 — MANUAL (a Markdown ADR has no unit test). Author the file with the house format (TOC of anchor-linked headings first; no emojis), sections: Status; Context; Decision; Required behaviour; Security posture; Out of scope; Provenance. It must state, at minimum:
  - The rig authenticates by exchanging a service-role-minted **magic-link hashed token** via `verifyOTP(tokenHash:type:.email)` (`AuthService.signInWithTokenHash`), gated `#if DEBUG` **and** `DeviceEnvironment.isSimulator` — never a device, never Release. Service-role keys live only in the Group C helper env, never in git.
  - The rig flags deliberately do **not** end in `Rig`/`Repro`/`Probe`, so `debugRigActive` stays false and the real sign-in gate is exercised (dismissed by real provisioning), and the app reaches the real `mainScene`, not a self-contained rig view.
  - The world builds **on device** because `enrol_person` and the group-key distribution need this account's identity key (Enclave software fallback on the sim); the shared Click is `.peer` (streaming-capable), P is enrolled into the family Click and cross-Click-opted into the shared Click (real content-key re-wrap), and membership/capture grants converge via idempotent re-runs.
  - Test-account safety is enforced server-side (`account.is_test_rig` + `reset_test_account_world` raising for non-rig accounts — Group A, migration 0095); no test biometrics ship in the app bundle (staged into Documents via `ABRigStaging`).
- [ ] Step 2 — MANUAL verify format: the file starts with a `## Table of Contents` whose anchors match the headings, contains no emojis, and status reads `Accepted, 2026-07-24.` Confirm the number is unused:
```
git ls-tree -r --name-only origin/main -- docs/adr | grep 0052 || echo "0052 free"
```
PASS = `0052 free` and the TOC anchors resolve.
- [ ] Step 3 — Commit:
```
git add docs/adr/0052-sim-gated-ab-test-auth-and-on-device-world-build.md
git commit -m "docs(a-b-rig): ADR-0052 sim-gated A-B test-auth + on-device world build"
```


---


## Group C — Driver + bench tooling (sequences, scripts, report, runbook)

> Home for every task in this group is **main** (the bench-canonical rule: `ios/testbench/**` and `scripts/**` live on `main`, edited via an ephemeral worktree off `main`, never on the shared checkout). Group C consumes Group A's server surface (`reset_test_account_world`, the existing `get_account_id_by_email`) and Group B's launch-arg entry + a11y identifiers; it does not modify app or server code.

> NOTE: No `@supabase/supabase-js` is vendored and there is no root `package.json` (`scripts/vendor/` holds only browser JS; existing `.mjs` scripts use node built-ins only). The two service-role scripts therefore call the same GoTrue admin + PostgREST RPC endpoints the SDK wraps, via node's global `fetch` (node v24 present) — zero-install, matching the repo's no-vendored-deps posture. The locked contract phrase `supabase.auth.admin.generateLink({type:'magiclink', email})` names the primitive; `POST /auth/v1/admin/generate_link {type:'magiclink'}` is that exact primitive over REST.

---

### Task C1: Sequence schema doc + validator
**Home:** main
**Files:**
- Create: `ios/testbench/ab-rig/sequences/SCHEMA.md`
- Create: `scripts/ab-rig/validate-sequence.mjs`
- Test: inline fixtures written by the smoke run (below), plus `node --check`
**Interfaces:**
- Produces (consumed by C2, C6, C7): the frozen enums — `flow ∈ {recognition,lighttable,rekey}`; `actor ∈ {A,B,none}`; `action ∈ {signIn,buildWorld,importFixture,openLightTable,enableProvenance,readProvenance,publishFlick,discardCut,rotateKey,wait,confirmRecognised}`; `check ∈ {tree,eye}`; `assert.kind ∈ {provenance,marker,pocketAbsent,onTableCount,keyVersionAdvanced}`. Exit 0 = valid, exit 1 = invalid (fail loud).
- Consumes: the locked sequence-file schema from the design contract.

- [ ] Step 1: Write the failing check. There is no automated unit harness for a standalone node validator here; the honest test is `node --check` + a functional smoke that runs the validator against a known-bad and a known-good sequence. Create the smoke driver first so it fails because the validator does not exist yet:

```bash
mkdir -p /tmp/ab-c1
cat > /tmp/ab-c1/bad.json <<'JSON'
{ "flow":"nope", "resetAccounts":["A","C"],
  "steps":[ { "n":1, "actor":"X", "action":"teleport", "expect":"", "check":"vibes" } ] }
JSON
cat > /tmp/ab-c1/good.json <<'JSON'
{ "flow":"recognition", "description":"smoke", "resetAccounts":["A","B"],
  "steps":[ { "n":1, "actor":"A", "action":"signIn", "expect":"A reaches the camera scene", "check":"tree" },
            { "n":2, "actor":"B", "action":"readProvenance", "expect":"kept 1",
              "check":"tree", "assert":{ "kind":"provenance", "kept":1, "comparator":"eq" } } ] }
JSON
```

- [ ] Step 2: Run it, expect FAIL:
```bash
node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/validate-sequence.mjs /tmp/ab-c1/good.json
# expected: "Error: Cannot find module '.../scripts/ab-rig/validate-sequence.mjs'" (non-zero exit)
```

- [ ] Step 3: Implement `scripts/ab-rig/validate-sequence.mjs`:

```js
#!/usr/bin/env node
// Validate one or more A-B rig sequence files against the locked schema.
// Usage: node scripts/ab-rig/validate-sequence.mjs <file.json> [<file.json> ...]
// Exit 0 = all valid; exit 1 = any invalid (fail loud, per no-silent-fallback).
import { readFileSync } from 'node:fs';

const FLOWS   = new Set(['recognition', 'lighttable', 'rekey']);
const ACTORS  = new Set(['A', 'B', 'none']);
const ACTIONS = new Set(['signIn', 'buildWorld', 'importFixture', 'openLightTable',
  'enableProvenance', 'readProvenance', 'publishFlick', 'discardCut', 'rotateKey',
  'wait', 'confirmRecognised']);
const CHECKS  = new Set(['tree', 'eye']);
const ASSERTS = new Set(['provenance', 'marker', 'pocketAbsent', 'onTableCount', 'keyVersionAdvanced']);

function validate(path) {
  const errs = [];
  let doc;
  try { doc = JSON.parse(readFileSync(path, 'utf8')); }
  catch (e) { return [`${path}: not valid JSON — ${e.message}`]; }

  if (!FLOWS.has(doc.flow)) errs.push(`flow "${doc.flow}" not in {${[...FLOWS]}}`);
  if (typeof doc.description !== 'string' || !doc.description.trim())
    errs.push('description must be a non-empty string');
  if (!Array.isArray(doc.resetAccounts) || doc.resetAccounts.some(a => a !== 'A' && a !== 'B'))
    errs.push('resetAccounts must be an array drawn from ["A","B"]');
  if (!Array.isArray(doc.steps) || doc.steps.length === 0)
    errs.push('steps must be a non-empty array');

  (doc.steps || []).forEach((s, i) => {
    const at = `step[${i}] (n=${s && s.n})`;
    if (!Number.isInteger(s.n)) errs.push(`${at}: n must be an integer`);
    if (!ACTORS.has(s.actor)) errs.push(`${at}: actor "${s.actor}" not in {${[...ACTORS]}}`);
    if (!ACTIONS.has(s.action)) errs.push(`${at}: action "${s.action}" not in the actions enum`);
    if (typeof s.expect !== 'string' || !s.expect.trim()) errs.push(`${at}: expect must be non-empty prose`);
    if (!CHECKS.has(s.check)) errs.push(`${at}: check "${s.check}" not in {${[...CHECKS]}}`);
    if (s.args !== undefined && (typeof s.args !== 'object' || Array.isArray(s.args) || s.args === null))
      errs.push(`${at}: args, when present, must be an object`);
    if (s.assert !== undefined) {
      if (typeof s.assert !== 'object' || s.assert === null) errs.push(`${at}: assert must be an object`);
      else if (!ASSERTS.has(s.assert.kind)) errs.push(`${at}: assert.kind "${s.assert.kind}" not in the assert enum`);
      else validateAssert(s.assert, at, errs);
    }
  });

  // n values must be unique and strictly ascending — a driver runs them in file order.
  const ns = (doc.steps || []).map(s => s.n);
  if (ns.some((n, i) => i > 0 && !(n > ns[i - 1]))) errs.push('step n values must strictly ascend');

  return errs.map(e => `${path}: ${e}`);
}

function validateAssert(a, at, errs) {
  switch (a.kind) {
    case 'provenance':
      if (['kept', 'obscured', 'removed'].every(k => a[k] === undefined))
        errs.push(`${at}: provenance assert needs at least one of kept/obscured/removed`);
      if (a.comparator !== undefined && !['eq', 'gte'].includes(a.comparator))
        errs.push(`${at}: provenance.comparator must be "eq" or "gte"`);
      break;
    case 'marker':
      if (!Number.isInteger(a.faceIndex)) errs.push(`${at}: marker.faceIndex must be an integer`);
      if (typeof a.subject !== 'string' || !a.subject.trim())
        errs.push(`${at}: marker.subject must be a name string or "stranger"`);
      break;
    case 'pocketAbsent':
      if (typeof a.of !== 'string' || !a.of.trim()) errs.push(`${at}: pocketAbsent.of must be "original" or an id string`);
      break;
    case 'onTableCount':
      if (!Number.isInteger(a.count)) errs.push(`${at}: onTableCount.count must be an integer`);
      break;
    case 'keyVersionAdvanced':
      if (a.from !== undefined && !Number.isInteger(a.from)) errs.push(`${at}: keyVersionAdvanced.from, when present, must be an integer`);
      break;
  }
}

const files = process.argv.slice(2);
if (files.length === 0) { console.error('usage: validate-sequence.mjs <file.json> [...]'); process.exit(1); }
let bad = 0;
for (const f of files) {
  const errs = validate(f);
  if (errs.length) { bad++; errs.forEach(e => console.error('FAIL ' + e)); }
  else console.log('OK   ' + f);
}
process.exit(bad ? 1 : 0);
```

  Then write `ios/testbench/ab-rig/sequences/SCHEMA.md` documenting the schema (TOC first, per the markdown rule). It states: the top-level object (`flow`, `description`, `resetAccounts`, `steps`); the six step fields (`n`, `actor`, `action`, `expect`, `check`, optional `args`, optional `assert`); the four enums verbatim; the per-`assert.kind` shapes (`provenance {kept?,obscured?,removed?,comparator?}` read from `lt-band-provenance-label` **after** an `enableProvenance` step; `marker {faceIndex,subject}` read from `lighttable.marker.subject.<faceIndex>`; `pocketAbsent {of}`; `onTableCount {count}` read from `lt-band-status-chip`; `keyVersionAdvanced {from?}`); that fixtures are referenced in `args` by bench **test-case number** (`testcases.json`) or content **hash**, and persons are **NAME** strings resolved against `ios/testbench/fixtures/roster.json` + `ios/testbench/ground-truth/<n>.json`; that the recognition threshold is **not** a field — recognised/stranger is decided on-device against `Matcher.defaultThreshold`, never a literal in the file; and that a step with `check:"tree"` and no `assert` is a free-text tree search of its `expect` (used where no typed assert kind applies, e.g. "P appears in A's roster"), while the typed `assert` kinds are the load-bearing programmatic gates. A `+ eye` visual judgement is always its own separate `check:"eye"` step, keeping the locked field set closed.

- [ ] Step 4: Run, expect PASS:
```bash
node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/validate-sequence.mjs /tmp/ab-c1/bad.json  ; echo "exit=$?"   # prints multiple FAIL lines, exit=1
node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/validate-sequence.mjs /tmp/ab-c1/good.json ; echo "exit=$?"   # prints "OK  .../good.json", exit=0
node --check /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/validate-sequence.mjs && echo "syntax ok"
```

- [ ] Step 5: Commit:
```bash
git add scripts/ab-rig/validate-sequence.mjs ios/testbench/ab-rig/sequences/SCHEMA.md
git commit -m "feat(ab-rig): sequence schema doc + validator" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task C2: The three flow sequence files
**Home:** main
**Files:**
- Create: `ios/testbench/ab-rig/sequences/recognition.json`
- Create: `ios/testbench/ab-rig/sequences/lighttable.json`
- Create: `ios/testbench/ab-rig/sequences/rekey.json`
- Test: `scripts/ab-rig/validate-sequence.mjs` (C1) run over all three
**Interfaces:**
- Consumes: C1's validator + enums; the design spec's three step tables; bench fixture **case 5** (`testcases.json` → `IMG_1844.HEIC`) whose `ground-truth/5.json` labels face `1` recognised person **"lauren"**, face `0` **stranger** — the canonical "P + stranger" fixture (P = "lauren"). Group B's launch args (`-ABBuildWorld`, `-ABRole`, `-ABClickName`, `-ABPersonName`, `-ABPeerEmail`, `-ABImportFixture`).
- Produces: the three declarative sequences the driver/RUNBOOK (C7) execute and the report (C6) summarises.

- [ ] Step 1: The test is the C1 validator (a true schema check), so no separate unit test. Confirm the validator currently has nothing to pass by running it against the not-yet-created files:

- [ ] Step 2: Run it, expect FAIL:
```bash
node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/validate-sequence.mjs \
  ios/testbench/ab-rig/sequences/recognition.json
# expected: "recognition.json: not valid JSON — ENOENT ..." style error, exit 1
```

- [ ] Step 3: Implement the three files.

`recognition.json`:
```json
{
  "flow": "recognition",
  "description": "Crown jewel: A enrols person P; B imports a P+stranger fixture through the real ModeBImporter and recognises P under A's shared group key.",
  "resetAccounts": ["A", "B"],
  "steps": [
    { "n": 1, "actor": "A", "action": "signIn",
      "expect": "A verifies its magic-link token hash and lands on the real camera scene",
      "check": "tree" },
    { "n": 2, "actor": "A", "action": "buildWorld",
      "args": { "role": "admin", "clickName": "AB Rig Click", "person": "lauren", "peerEmail": "$AB_ACCOUNT_B_EMAIL" },
      "expect": "A creates the Click, enrols person lauren from the seeded roster, and invites B; lauren appears in A's People list",
      "check": "tree" },
    { "n": 3, "actor": "B", "action": "signIn",
      "expect": "B verifies its token hash and lands on the real camera scene",
      "check": "tree" },
    { "n": 4, "actor": "B", "action": "buildWorld",
      "args": { "role": "member", "peerEmail": "$AB_ACCOUNT_A_EMAIL" },
      "expect": "B joins A's Click, accepts capture, and receives the distributed group key",
      "check": "tree" },
    { "n": 5, "actor": "B", "action": "importFixture",
      "args": { "fixture": 2 },
      "expect": "The bundled fixture (case 5, IMG_1844.HEIC) imports through ModeBImporter and the Light Table opens on the develop",
      "check": "tree",
      "assert": { "kind": "onTableCount", "count": 1 } },
    { "n": 6, "actor": "B", "action": "enableProvenance",
      "expect": "The provenance summary mounts so kept/obscured counts become readable",
      "check": "tree" },
    { "n": 7, "actor": "B", "action": "readProvenance",
      "expect": "Exactly one face kept (the recognised child) and one obscured (the stranger)",
      "check": "tree",
      "assert": { "kind": "provenance", "kept": 1, "obscured": 1, "comparator": "eq" } },
    { "n": 8, "actor": "B", "action": "confirmRecognised",
      "args": { "person": "lauren", "faceIndex": 1 },
      "expect": "The recognised marker on face 1 names lauren",
      "check": "tree",
      "assert": { "kind": "marker", "faceIndex": 1, "subject": "lauren" } },
    { "n": 9, "actor": "B", "action": "confirmRecognised",
      "args": { "person": "stranger", "faceIndex": 0 },
      "expect": "Face 0 is marked stranger",
      "check": "tree",
      "assert": { "kind": "marker", "faceIndex": 0, "subject": "stranger" } },
    { "n": 10, "actor": "B", "action": "readProvenance",
      "expect": "The stranger's face is obscured — the blur covers it and reads naturally",
      "check": "eye" }
  ]
}
```

`lighttable.json`:
```json
{
  "flow": "lighttable",
  "description": "Publish/shred: B reviews the imported develop, flicks it up to publish, the stranger blur bakes in, and the cleartext original is crypto-shredded out of the encrypted pocket.",
  "resetAccounts": ["A", "B"],
  "steps": [
    { "n": 1, "actor": "A", "action": "signIn",
      "expect": "A reaches the camera scene", "check": "tree" },
    { "n": 2, "actor": "A", "action": "buildWorld",
      "args": { "role": "admin", "clickName": "AB Rig Click", "person": "lauren", "peerEmail": "$AB_ACCOUNT_B_EMAIL" },
      "expect": "A enrols lauren and invites B", "check": "tree" },
    { "n": 3, "actor": "B", "action": "signIn",
      "expect": "B reaches the camera scene", "check": "tree" },
    { "n": 4, "actor": "B", "action": "buildWorld",
      "args": { "role": "member", "peerEmail": "$AB_ACCOUNT_A_EMAIL" },
      "expect": "B joins the Click and receives the group key", "check": "tree" },
    { "n": 5, "actor": "B", "action": "importFixture",
      "args": { "fixture": 2 },
      "expect": "Case 2 imports and the Light Table opens with one develop on the table",
      "check": "tree",
      "assert": { "kind": "onTableCount", "count": 1 } },
    { "n": 6, "actor": "B", "action": "openLightTable",
      "expect": "The Light Table review surface shows the develop with its index/total status chip",
      "check": "tree",
      "assert": { "kind": "onTableCount", "count": 1 } },
    { "n": 7, "actor": "B", "action": "publishFlick",
      "expect": "A south flick publishes the develop to Photos and removes it from the table",
      "check": "tree",
      "assert": { "kind": "onTableCount", "count": 0 } },
    { "n": 8, "actor": "B", "action": "publishFlick",
      "expect": "The published photo's blur fully covers the stranger's face and the melt reads naturally",
      "check": "eye" },
    { "n": 9, "actor": "B", "action": "publishFlick",
      "expect": "The cleartext original is crypto-shredded out of the encrypted pocket after publish",
      "check": "tree",
      "assert": { "kind": "pocketAbsent", "of": "original" } }
  ]
}
```

`rekey.json`:
```json
{
  "flow": "rekey",
  "description": "Re-key churn: B recognises P under the current group key; A removes B / rotates the key; after propagation B re-imports and no longer recognises P under the new key (forward-only revocation).",
  "resetAccounts": ["A", "B"],
  "steps": [
    { "n": 1, "actor": "A", "action": "signIn",
      "expect": "A reaches the camera scene", "check": "tree" },
    { "n": 2, "actor": "A", "action": "buildWorld",
      "args": { "role": "admin", "clickName": "AB Rig Click", "person": "lauren", "peerEmail": "$AB_ACCOUNT_B_EMAIL" },
      "expect": "A enrols lauren and invites B", "check": "tree" },
    { "n": 3, "actor": "B", "action": "signIn",
      "expect": "B reaches the camera scene", "check": "tree" },
    { "n": 4, "actor": "B", "action": "buildWorld",
      "args": { "role": "member", "peerEmail": "$AB_ACCOUNT_A_EMAIL" },
      "expect": "B joins the Click and receives the group key", "check": "tree" },
    { "n": 5, "actor": "B", "action": "importFixture",
      "args": { "fixture": 2 },
      "expect": "B imports case 5 and recognises lauren under the current key",
      "check": "tree",
      "assert": { "kind": "marker", "faceIndex": 1, "subject": "lauren" } },
    { "n": 6, "actor": "A", "action": "rotateKey",
      "args": { "reason": "removeMember", "peer": "B" },
      "expect": "A removes B and the group key version advances",
      "check": "tree",
      "assert": { "kind": "keyVersionAdvanced" } },
    { "n": 7, "actor": "none", "action": "wait",
      "args": { "seconds": 10, "until": "keyActive" },
      "expect": "The new key becomes active on B within seconds",
      "check": "tree" },
    { "n": 8, "actor": "B", "action": "importFixture",
      "args": { "fixture": 2 },
      "expect": "B re-imports case 5 and lauren is NO LONGER recognised — face 1 now reads stranger under the new key",
      "check": "tree",
      "assert": { "kind": "marker", "faceIndex": 1, "subject": "stranger" } }
  ]
}
```

- [ ] Step 4: Run, expect PASS:
```bash
node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/validate-sequence.mjs \
  ios/testbench/ab-rig/sequences/recognition.json \
  ios/testbench/ab-rig/sequences/lighttable.json \
  ios/testbench/ab-rig/sequences/rekey.json
# expected: three "OK  ..." lines, exit 0
```

- [ ] Step 5: Commit:
```bash
git add ios/testbench/ab-rig/sequences/recognition.json ios/testbench/ab-rig/sequences/lighttable.json ios/testbench/ab-rig/sequences/rekey.json
git commit -m "feat(ab-rig): recognition, lighttable, rekey flow sequences" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task C3: mint-session helper
**Home:** main
**Files:**
- Create: `scripts/ab-rig/mint-session.mjs`
- Modify: `.gitignore` (append `scripts/ab-rig/.sims.env`)
- Test: `node --check` + a no-env / no-arg fail-loud smoke
**Interfaces:**
- Consumes: env `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`; GoTrue admin `POST /auth/v1/admin/generate_link` with `{type:'magiclink', email}`.
- Produces: on stdout a single JSON line `{"email":"...","hashedToken":"...","verificationType":"magiclink"}` that the driver reads and passes as `-ABTestTokenHash <hashedToken>` to the sim launch. Never writes a token to disk.

- [ ] Step 1: This is a service-role network helper; a true unit test would hit staging, so the automated gate is `node --check` plus a **fail-loud smoke** (no env, no arg) — a real, deterministic check of the guard paths. Manual verification against staging is called out in Step 4.

- [ ] Step 2: Run it, expect FAIL (file absent):
```bash
node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/mint-session.mjs a@example.com
# expected: "Cannot find module ...mint-session.mjs" (non-zero)
```

- [ ] Step 3: Implement `scripts/ab-rig/mint-session.mjs`:

```js
#!/usr/bin/env node
// Mint a short-lived magic-link token hash for ONE named test-rig account.
// Usage: SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... \
//        node scripts/ab-rig/mint-session.mjs <email>
// Prints one JSON line: {"email","hashedToken","verificationType"} for the driver
// to pass as -ABTestTokenHash. Service-role key comes from env only; nothing is
// written to disk. Fails loud (no silent fallback) on missing env/arg or API error.
const { SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY } = process.env;
const email = process.argv[2];

function die(msg) { console.error('mint-session: ' + msg); process.exit(1); }
if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY)
  die('SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set (staging, service role)');
if (!email) die('usage: mint-session.mjs <email>');

const base = SUPABASE_URL.replace(/\/+$/, '');
const res = await fetch(`${base}/auth/v1/admin/generate_link`, {
  method: 'POST',
  headers: {
    'apikey': SUPABASE_SERVICE_ROLE_KEY,
    'Authorization': `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`,
    'Content-Type': 'application/json',
  },
  body: JSON.stringify({ type: 'magiclink', email }),
}).catch(e => die(`network error reaching GoTrue admin: ${e.message}`));

const text = await res.text();
if (!res.ok) die(`generate_link failed (${res.status}): ${text}`);

let body;
try { body = JSON.parse(text); } catch { die(`generate_link returned non-JSON: ${text}`); }
// GoTrue flattens properties to top-level on the admin REST endpoint; older shapes
// nest them under .properties. Accept either.
const hashedToken = body.hashed_token ?? body.properties?.hashed_token;
const verificationType = body.verification_type ?? body.properties?.verification_type ?? 'magiclink';
if (!hashedToken) die(`no hashed_token in response: ${text}`);

process.stdout.write(JSON.stringify({ email, hashedToken, verificationType }) + '\n');
```

  Then append to `.gitignore`: `scripts/ab-rig/.sims.env` (used by C5; no tokens are ever persisted, but the sims-UDID dotfile is machine-local).

- [ ] Step 4: Run, expect PASS. **Automated fail-loud smoke** (real, no staging needed):
```bash
node --check /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/mint-session.mjs && echo "syntax ok"
( unset SUPABASE_URL SUPABASE_SERVICE_ROLE_KEY; \
  node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/mint-session.mjs a@example.com; echo "exit=$?" )
# expected: "mint-session: SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set ...", exit=1
SUPABASE_URL=x SUPABASE_SERVICE_ROLE_KEY=y node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/mint-session.mjs; echo "exit=$?"
# expected: "mint-session: usage: mint-session.mjs <email>", exit=1
```
  **MANUAL** (against staging, when running a real pass): `SUPABASE_URL=<staging-url> SUPABASE_SERVICE_ROLE_KEY=<key> node scripts/ab-rig/mint-session.mjs "$AB_ACCOUNT_A_EMAIL"` — PASS = one JSON line with a non-empty `hashedToken`.

- [ ] Step 5: Commit:
```bash
git add scripts/ab-rig/mint-session.mjs .gitignore
git commit -m "feat(ab-rig): mint-session magic-link token-hash helper (service-role)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task C4: reset-world helper
**Home:** main
**Files:**
- Create: `scripts/ab-rig/reset-world.mjs`
- Test: `node --check` + a `--dry-run` / no-env fail-loud smoke
**Interfaces:**
- Consumes: env `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `AB_ACCOUNT_A_EMAIL`, `AB_ACCOUNT_B_EMAIL`; the existing service-role RPC `get_account_id_by_email(p_email)` (`supabase/schema/functions/get_account_id_by_email.sql`, returns `uuid|null`); Group A's `reset_test_account_world(p_account_id uuid)` (SECURITY DEFINER, raises unless `account.is_test_rig`).
- Produces: resets both test accounts to baseline before a run. `--dry-run` validates config and prints the plan without touching the network.

- [ ] Step 1: Same class as C3 — network helper against staging. Automated gate is `node --check` + a `--dry-run` smoke that exercises env validation without a live call. Manual staging verification in Step 4.

- [ ] Step 2: Run it, expect FAIL (file absent):
```bash
node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/reset-world.mjs --dry-run
# expected: "Cannot find module ...reset-world.mjs" (non-zero)
```

- [ ] Step 3: Implement `scripts/ab-rig/reset-world.mjs`:

```js
#!/usr/bin/env node
// Reset BOTH A-B test-rig accounts' worlds to baseline before a run.
// Usage: SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... \
//        AB_ACCOUNT_A_EMAIL=... AB_ACCOUNT_B_EMAIL=... \
//        node scripts/ab-rig/reset-world.mjs [--dry-run]
// Resolves each email to its account id via get_account_id_by_email, then calls
// reset_test_account_world(p_account_id). That RPC itself refuses any account not
// flagged is_test_rig, so a mis-pointed run cannot wipe a real account's world.
const { SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, AB_ACCOUNT_A_EMAIL, AB_ACCOUNT_B_EMAIL } = process.env;
const dryRun = process.argv.includes('--dry-run');

function die(msg) { console.error('reset-world: ' + msg); process.exit(1); }
if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY)
  die('SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set (staging, service role)');
if (!AB_ACCOUNT_A_EMAIL || !AB_ACCOUNT_B_EMAIL)
  die('AB_ACCOUNT_A_EMAIL and AB_ACCOUNT_B_EMAIL must be set');

const base = SUPABASE_URL.replace(/\/+$/, '');
const headers = {
  'apikey': SUPABASE_SERVICE_ROLE_KEY,
  'Authorization': `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`,
  'Content-Type': 'application/json',
};

async function rpc(fn, body) {
  const res = await fetch(`${base}/rest/v1/rpc/${fn}`, {
    method: 'POST', headers, body: JSON.stringify(body),
  }).catch(e => die(`network error calling ${fn}: ${e.message}`));
  const text = await res.text();
  if (!res.ok) die(`${fn} failed (${res.status}): ${text}`);
  return text ? JSON.parse(text) : null;
}

const emails = [['A', AB_ACCOUNT_A_EMAIL], ['B', AB_ACCOUNT_B_EMAIL]];

if (dryRun) {
  console.log('reset-world --dry-run: config OK. Would reset:');
  for (const [label, email] of emails) console.log(`  ${label}: get_account_id_by_email("${email}") -> reset_test_account_world(<id>)`);
  process.exit(0);
}

for (const [label, email] of emails) {
  const id = await rpc('get_account_id_by_email', { p_email: email });
  if (!id) die(`no account for ${label} email "${email}" (get_account_id_by_email returned null)`);
  await rpc('reset_test_account_world', { p_account_id: id });
  console.log(`reset ${label}: ${email} (${id}) -> baseline`);
}
console.log('reset-world: both test accounts reset.');
```

- [ ] Step 4: Run, expect PASS. **Automated smoke** (no staging needed):
```bash
node --check /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/reset-world.mjs && echo "syntax ok"
( unset SUPABASE_URL SUPABASE_SERVICE_ROLE_KEY; \
  node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/reset-world.mjs --dry-run; echo "exit=$?" )
# expected: "reset-world: SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set ...", exit=1
SUPABASE_URL=x SUPABASE_SERVICE_ROLE_KEY=y AB_ACCOUNT_A_EMAIL=a@x AB_ACCOUNT_B_EMAIL=b@x \
  node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/reset-world.mjs --dry-run; echo "exit=$?"
# expected: "config OK. Would reset:" plus two plan lines, exit=0
```
  **MANUAL** (against staging, once Group A's RPC + 0095 flag are applied): run without `--dry-run` with real staging env — PASS = "both test accounts reset." and no error; pointing it at a non-`is_test_rig` account must surface the RPC's raised exception, not a silent reset.

- [ ] Step 5: Commit:
```bash
git add scripts/ab-rig/reset-world.mjs
git commit -m "feat(ab-rig): reset-world helper resets both test accounts via RPC" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task C5: boot-two-sims + install scripts
**Home:** main
**Files:**
- Create: `scripts/ab-rig/boot-two-sims.sh`
- Create: `scripts/ab-rig/install.sh`
- Test: `bash -n` syntax gate + a manual boot/install verification
**Interfaces:**
- Consumes: `xcrun simctl`; the rig device-truth law (iPhone 17 Pro sim). Env override `AB_DEVICE_TYPE` (default `iPhone 17 Pro`).
- Produces: two booted sims named `ab-rig-A` / `ab-rig-B`; writes their UDIDs to `scripts/ab-rig/.sims.env` (gitignored, from C3) as `AB_SIM_A_UDID` / `AB_SIM_B_UDID` for the driver + `install.sh` to source.

- [ ] Step 1: Booting simulators and installing an app cannot be unit-tested; the deterministic gate is `bash -n` (syntax) and the operational check is manual (Step 4, honest MANUAL VERIFICATION).

- [ ] Step 2: Run it, expect FAIL (file absent):
```bash
bash /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/boot-two-sims.sh
# expected: "No such file or directory"
```

- [ ] Step 3: Implement.

`scripts/ab-rig/boot-two-sims.sh`:
```bash
#!/usr/bin/env bash
# Boot the two A-B rig simulators (device-truth law: iPhone 17 Pro sim), creating
# them on first run, and record their UDIDs to scripts/ab-rig/.sims.env for the
# driver + install.sh. Idempotent: re-running reuses existing devices.
set -euo pipefail
DEVICE_TYPE="${AB_DEVICE_TYPE:-iPhone 17 Pro}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$HERE/.sims.env"

# Newest available iOS runtime identifier (e.g. com.apple.CoreSimulator.SimRuntime.iOS-18-0).
RUNTIME="$(xcrun simctl list runtimes --json \
  | python3 -c 'import json,sys; rs=[r for r in json.load(sys.stdin)["runtimes"] if r.get("isAvailable") and "iOS" in r["name"]]; print(sorted(rs,key=lambda r:r["version"])[-1]["identifier"])')"

ensure_sim() {
  local name="$1" udid
  udid="$(xcrun simctl list devices --json \
    | python3 -c "import json,sys; d=json.load(sys.stdin)['devices']; print(next((x['udid'] for rs in d.values() for x in rs if x['name']=='$name'), ''))")"
  if [ -z "$udid" ]; then
    udid="$(xcrun simctl create "$name" "$DEVICE_TYPE" "$RUNTIME")"
    echo "created $name ($udid)" >&2
  fi
  xcrun simctl boot "$udid" 2>/dev/null || true   # already-booted is fine
  echo "$udid"
}

A_UDID="$(ensure_sim ab-rig-A)"
B_UDID="$(ensure_sim ab-rig-B)"
open -a Simulator

cat > "$ENV_FILE" <<EOF
# Written by boot-two-sims.sh — machine-local, gitignored.
AB_SIM_A_UDID=$A_UDID
AB_SIM_B_UDID=$B_UDID
EOF
echo "Booted ab-rig-A=$A_UDID  ab-rig-B=$B_UDID"
echo "Wrote $ENV_FILE"
```

`scripts/ab-rig/install.sh`:
```bash
#!/usr/bin/env bash
# Install the debug .app on BOTH A-B rig simulators.
# Usage: scripts/ab-rig/install.sh /path/to/MyClick.app
# Sources scripts/ab-rig/.sims.env (written by boot-two-sims.sh) for the UDIDs.
set -euo pipefail
APP_PATH="${1:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$HERE/.sims.env"

[ -n "$APP_PATH" ] || { echo "usage: install.sh /path/to/MyClick.app" >&2; exit 1; }
[ -d "$APP_PATH" ] || { echo "install.sh: no app bundle at $APP_PATH" >&2; exit 1; }
[ -f "$ENV_FILE" ] || { echo "install.sh: $ENV_FILE missing — run boot-two-sims.sh first" >&2; exit 1; }
# shellcheck disable=SC1090
. "$ENV_FILE"
: "${AB_SIM_A_UDID:?missing AB_SIM_A_UDID in .sims.env}"
: "${AB_SIM_B_UDID:?missing AB_SIM_B_UDID in .sims.env}"

for udid in "$AB_SIM_A_UDID" "$AB_SIM_B_UDID"; do
  xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1 || xcrun simctl boot "$udid" || true
  xcrun simctl install "$udid" "$APP_PATH"
  echo "installed on $udid"
done
echo "install.sh: done on both rig sims."
```

- [ ] Step 4: **MANUAL VERIFICATION** (this is a manual check — no unit test):
```bash
bash -n /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/boot-two-sims.sh && echo "boot syntax ok"
bash -n /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/install.sh && echo "install syntax ok"
chmod +x scripts/ab-rig/boot-two-sims.sh scripts/ab-rig/install.sh
bash scripts/ab-rig/boot-two-sims.sh
```
  PASS = Simulator.app opens showing two devices `ab-rig-A` and `ab-rig-B` booted, and `scripts/ab-rig/.sims.env` contains two UDID lines. Then, after a debug build exists (Group B's app; `xcodegen` + `xcodebuild` per project convention), `bash scripts/ab-rig/install.sh <path>/MyClick.app` prints "installed on <udid>" twice — PASS = the myClick icon appears on both sims.

- [ ] Step 5: Commit:
```bash
git add scripts/ab-rig/boot-two-sims.sh scripts/ab-rig/install.sh
git commit -m "feat(ab-rig): boot two rig sims + install debug app on both" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task C6: run-report generator
**Home:** main
**Files:**
- Create: `scripts/ab-rig/build-report.mjs`
- Test: `node --check` + a smoke run over a synthetic run dir, asserting `report.html` content
**Interfaces:**
- Consumes: a **run dir** containing paired checkpoint screenshots and a `verdicts.json` written by the driver. `verdicts.json` shape (Group C owns it): `{ flow, description, mode, startedAt, threshold?, summary:{pass,fail,eye,total}, checkpoints:[ { n, actor, action, verdict:"PASS|FAIL|EYE", expect, detail?, notes?:[string], shotA?, shotB? } ] }`. Screenshots referenced by filename relative to the run dir.
- Produces: `<runDir>/report.html` — a self-contained (inline CSS/JS, no external deps) filmstrip, Sim A over Sim B per checkpoint, PASS/FAIL/EYE chips, logged notes, top-line summary, styled after `ios/testbench/web/index.html` (dark `#111`, `#4a9eff` accent, `#2ecc71`/`#e74c3c` verdict colours, amber `#f39c12` for EYE). Images are referenced by relative path (the report lives inside the run dir alongside the PNGs).

- [ ] Step 1: Write the failing smoke. It builds a synthetic run dir and asserts the generated HTML — a real, deterministic check of the generator's output (the visual look is a separate manual eyeball):
```bash
mkdir -p /tmp/ab-c6/run
printf 'A' > /tmp/ab-c6/run/cp5_A.png
printf 'B' > /tmp/ab-c6/run/cp5_B.png
cat > /tmp/ab-c6/run/verdicts.json <<'JSON'
{ "flow":"recognition", "description":"smoke", "mode":"unattended", "startedAt":"2026-07-24T10:00:00Z",
  "threshold":0.47,
  "summary":{"pass":1,"fail":0,"eye":1,"total":2},
  "checkpoints":[
    { "n":5, "actor":"B", "action":"importFixture", "verdict":"PASS",
      "expect":"Light Table opens", "detail":"onTableCount=1", "shotA":"cp5_A.png", "shotB":"cp5_B.png" },
    { "n":10, "actor":"B", "action":"readProvenance", "verdict":"EYE",
      "expect":"blur covers stranger", "notes":["melt looked slightly hard on the left edge"] } ] }
JSON
```

- [ ] Step 2: Run it, expect FAIL (file absent):
```bash
node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/build-report.mjs /tmp/ab-c6/run
# expected: "Cannot find module ...build-report.mjs" (non-zero)
```

- [ ] Step 3: Implement `scripts/ab-rig/build-report.mjs`:

```js
#!/usr/bin/env node
// Build a self-contained HTML run report from an A-B rig run dir + verdicts.json.
// Usage: node scripts/ab-rig/build-report.mjs <runDir>
// Writes <runDir>/report.html. Images are referenced by relative path (the report
// lives inside the run dir next to the PNGs). No external deps; inline CSS/JS.
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const runDir = process.argv[2];
function die(m) { console.error('build-report: ' + m); process.exit(1); }
if (!runDir) die('usage: build-report.mjs <runDir>');

let v;
try { v = JSON.parse(readFileSync(join(runDir, 'verdicts.json'), 'utf8')); }
catch (e) { die(`could not read ${join(runDir, 'verdicts.json')}: ${e.message}`); }

const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const chip = verdict => `<span class="chip ${esc(verdict.toLowerCase())}">${esc(verdict)}</span>`;

function shot(label, file) {
  if (!file) return `<div class="shot empty">${esc(label)}: no screenshot</div>`;
  return `<figure class="shot"><figcaption>Sim ${esc(label)}</figcaption>` +
         `<img loading="lazy" src="${esc(file)}" alt="Sim ${esc(label)} checkpoint" ` +
         `onclick="lightbox(this.src)"></figure>`;
}

function tile(cp) {
  const notes = (cp.notes || []).map(n => `<li>${esc(n)}</li>`).join('');
  return `<article class="tile ${esc(cp.verdict.toLowerCase())}">
    <header><span class="n">#${esc(cp.n)}</span>
      <span class="actor">Sim ${esc(cp.actor)}</span>
      <span class="action">${esc(cp.action)}</span>${chip(cp.verdict)}</header>
    <p class="expect">${esc(cp.expect)}</p>
    ${cp.detail ? `<p class="detail">${esc(cp.detail)}</p>` : ''}
    <div class="shots">${shot('A', cp.shotA)}${shot('B', cp.shotB)}</div>
    ${notes ? `<ul class="notes">${notes}</ul>` : ''}
  </article>`;
}

const s = v.summary || { pass: 0, fail: 0, eye: 0, total: (v.checkpoints || []).length };
const thresholdLine = (v.threshold !== undefined && v.threshold !== null)
  ? `<span class="meta">threshold (Matcher.defaultThreshold): ${esc(v.threshold)}</span>` : '';

const html = `<!DOCTYPE html>
<html lang="en"><head><meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>A-B rig run — ${esc(v.flow)}</title>
<style>
*,*::before,*::after{box-sizing:border-box;margin:0;padding:0}
body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;background:#111;color:#e0e0e0;padding:24px}
header.top{border-bottom:1px solid #333;padding-bottom:16px;margin-bottom:24px}
header.top h1{font-size:1.2rem;color:#fff;margin-bottom:4px}
header.top p{font-size:.85rem;color:#888}
.summary{display:flex;gap:12px;align-items:center;margin-top:12px;flex-wrap:wrap}
.meta{font-size:.75rem;color:#666;font-family:monospace}
.chip{font-size:.7rem;font-weight:700;padding:3px 9px;border-radius:12px;text-transform:uppercase;letter-spacing:.05em}
.chip.pass{background:#2ecc71;color:#000}.chip.fail{background:#e74c3c;color:#fff}.chip.eye{background:#f39c12;color:#000}
.grid{display:flex;flex-direction:column;gap:20px;max-width:820px}
.tile{background:#1a1a1a;border:1px solid #2a2a2a;border-left:4px solid #444;border-radius:8px;overflow:hidden}
.tile.pass{border-left-color:#2ecc71}.tile.fail{border-left-color:#e74c3c}.tile.eye{border-left-color:#f39c12}
.tile header{display:flex;align-items:center;gap:12px;padding:10px 16px;background:#222;border-bottom:1px solid #2a2a2a}
.tile .n{font-family:monospace;color:#4a9eff;font-weight:700}
.tile .actor{font-size:.78rem;color:#aaa}
.tile .action{font-size:.85rem;color:#ddd;font-weight:600;flex:1}
.tile .expect{padding:10px 16px 2px;font-size:.85rem;color:#ccc}
.tile .detail{padding:0 16px 8px;font-size:.75rem;color:#888;font-family:monospace}
.shots{display:grid;grid-template-columns:1fr;gap:1px;background:#2a2a2a}
.shot{background:#0d0d0d;padding:10px}
.shot figcaption{font-size:.7rem;text-transform:uppercase;letter-spacing:.08em;color:#666;margin-bottom:6px}
.shot img{display:block;max-width:100%;border-radius:4px;cursor:zoom-in}
.shot.empty{color:#555;font-size:.78rem;padding:16px}
.notes{padding:8px 16px 12px 34px;font-size:.8rem;color:#f1c40f}
#lb{position:fixed;inset:0;background:rgba(0,0,0,.9);display:none;align-items:center;justify-content:center;cursor:zoom-out;z-index:99}
#lb img{max-width:94vw;max-height:94vh}
</style></head><body>
<header class="top">
  <h1>A-B rig run — ${esc(v.flow)}</h1>
  <p>${esc(v.description || '')}</p>
  <div class="summary">
    ${chip('PASS')} ${esc(s.pass)} &nbsp; ${chip('FAIL')} ${esc(s.fail)} &nbsp; ${chip('EYE')} ${esc(s.eye)}
    <span class="meta">${esc(s.pass)}/${esc(s.total)} asserted PASS</span>
    <span class="meta">mode: ${esc(v.mode || '?')}</span>
    <span class="meta">${esc(v.startedAt || '')}</span>
    ${thresholdLine}
  </div>
</header>
<div class="grid">
${(v.checkpoints || []).map(tile).join('\n')}
</div>
<div id="lb" onclick="this.style.display='none'"><img id="lbimg" alt="full screenshot"></div>
<script>
function lightbox(src){var lb=document.getElementById('lb');document.getElementById('lbimg').src=src;lb.style.display='flex';}
</script>
</body></html>`;

const out = join(runDir, 'report.html');
writeFileSync(out, html);
console.log('build-report: wrote ' + out);
```

- [ ] Step 4: Run, expect PASS (automated content assertions):
```bash
node --check /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/build-report.mjs && echo "syntax ok"
node /Users/chm/dev/myclick-a-b-automated-testing/scripts/ab-rig/build-report.mjs /tmp/ab-c6/run
# expected: "build-report: wrote /tmp/ab-c6/run/report.html"
grep -q "A-B rig run — recognition" /tmp/ab-c6/run/report.html && echo "title ok"
grep -q 'class="chip eye"' /tmp/ab-c6/run/report.html && echo "eye chip ok"
grep -q 'src="cp5_A.png"' /tmp/ab-c6/run/report.html && echo "relative img ok"
grep -q "melt looked slightly hard" /tmp/ab-c6/run/report.html && echo "note ok"
grep -q "threshold (Matcher.defaultThreshold): 0.47" /tmp/ab-c6/run/report.html && echo "threshold-from-verdicts ok"
```
  PASS = all five echoes print. **MANUAL** (visual): `open /tmp/ab-c6/run/report.html` — the filmstrip renders dark, one tile per checkpoint with A-over-B panes and coloured chips; clicking a screenshot opens the lightbox.

- [ ] Step 5: Commit:
```bash
git add scripts/ab-rig/build-report.mjs
git commit -m "feat(ab-rig): self-contained run-report filmstrip generator" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task C7: Orchestrator RUNBOOK + Library registration
**Home:** main
**Files:**
- Create: `ios/testbench/ab-rig/RUNBOOK.md`
- Modify: `docs/library/library.json` (add RUNBOOK + SCHEMA entries under a "Testing rigs" group)
- Test: `node --check` on the JSON edit via the library builder + a manual read-through
**Interfaces:**
- Consumes: C1 (SCHEMA/validator), C2 (sequences), C3 (mint-session), C4 (reset-world), C5 (boot/install); Group B's launch args + a11y identifiers; the iOS-Simulator MCP tools (`mcp__Claude_Code_iOS_Simulator__control` actions `attach`/`launch`/`screenshot`/`tap`/`swipe`/`touch_path`, and the `ios-simulator` MCP `ui_*` readers).
- Produces: the human/orchestrator procedure for both run modes. There is **no compiled driver** — the RUNBOOK is the executable spec Claude follows.

- [ ] Step 1: A markdown runbook has no unit test; the deterministic gate is that the Library manifest still parses and rebuilds (`python3 scripts/build-library.py`), and the substantive check is a read-through against the design spec. Honest MANUAL VERIFICATION in Step 4.

- [ ] Step 2: Run it, expect FAIL (files absent):
```bash
test -f /Users/chm/dev/myclick-a-b-automated-testing/ios/testbench/ab-rig/RUNBOOK.md || echo "RUNBOOK missing (expected before implement)"
```

- [ ] Step 3: Implement `ios/testbench/ab-rig/RUNBOOK.md` (TOC first, per the markdown rule). It must contain, in full prose:

  1. **What this is** — the orchestrator (Claude) replaces Carl's hands; two sims, two staging test accounts (A, B), driven from the declarative sequences in `sequences/*.json`. Green-on-sim is a gate, not the device-truth verdict.
  2. **Prerequisites** — env: `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `AB_ACCOUNT_A_EMAIL`, `AB_ACCOUNT_B_EMAIL`; Group A's `reset_test_account_world` RPC + `is_test_rig` flag (migration 0095) applied on staging; a debug `MyClick.app` built (`xcodegen generate` then `xcodebuild` for the simulator, per project convention).
  3. **One-time / per-run setup** — `bash scripts/ab-rig/boot-two-sims.sh` (boots `ab-rig-A`/`ab-rig-B`, writes `.sims.env`); `bash scripts/ab-rig/install.sh <path>/MyClick.app`; `node scripts/ab-rig/reset-world.mjs` (baseline both accounts); `node scripts/ab-rig/validate-sequence.mjs sequences/<flow>.json` before executing.
  4. **Launching a sim as an account** — for actor A: `token=$(node scripts/ab-rig/mint-session.mjs "$AB_ACCOUNT_A_EMAIL")` → parse `hashedToken` → `control action:"launch"` on `AB_SIM_A_UDID` with launch args `-ABTestAccount A -ABTestTokenHash <hashedToken> -ABBuildWorld -ABRole admin -ABClickName "AB Rig Click" -ABPersonName lauren -ABPeerEmail "$AB_ACCOUNT_B_EMAIL"`; for actor B, the same with `-ABTestAccount B -ABRole member -ABPeerEmail "$AB_ACCOUNT_A_EMAIL"` and, when the flow's next B action is `importFixture`, add `-ABImportFixture IMG_1844.HEIC` (resolved from `args.fixture: 2` → `testcases.json` → photo filename). State plainly that these flags deliberately do **not** end in `Rig`/`Repro`/`Probe`, or `MyClickApp.debugRigActive` would suppress the sign-in gate and skip the very auth the rig depends on.
  5. **Executing each step** — a per-action table mapping every `action` to concrete MCP calls:
     - `signIn` / `buildWorld` → happen during launch (the launch args carry them); the checkpoint = wait, then read the tree to confirm the camera scene / roster.
     - `importFixture` → the fixture arrives via the `-ABImportFixture` launch arg feeding the **real** `ModeBImporter`; checkpoint = the Light Table opens (read `lt-band-status-chip`).
     - `openLightTable` → the review surface is the **Light Table** (`LightTableInspectEditor`), not `ReviewView`; read `lt-band-status-chip` for index/total.
     - `enableProvenance` → **must precede** any `readProvenance`: flip the Provenance toggle (in the floating toolbar) so `lt-band-provenance-label` mounts; assert nothing here, it is the prerequisite. Call this ordering out explicitly.
     - `readProvenance` → read `lighttable.provenance.pill` / `lt-band-provenance-label` ("Kept N Obscured N Removed N") and assert against `assert.provenance`.
     - `confirmRecognised` → read `lighttable.marker.subject.<faceIndex>`; its accessibility label is the recognised name or "stranger"; assert against `assert.marker`.
     - `publishFlick` / `discardCut` → **actuation, not observation**: publish = a **south flick**, keep = **swipe-down**, discard = **swipe-up cut** — all raw `DragGesture`s with no accessibility action, so they cannot be tapped. Inject a directional drag at coordinates via `control action:"swipe"` (or `touch_path`) on the target sim: get the develop's frame from the a11y tree, compute a start point inside it (well clear of any screen edge — a start within 4pt of an edge triggers the OS edge gesture, not a content drag), and drag ~40–60% of the develop's height in the required direction. Then assert via `onTableCount` / `pocketAbsent`.
     - `rotateKey` → performed by A (`-ABRole admin`); triggered through the app's remove-member / rotate control; assert `keyVersionAdvanced`.
     - `wait` → `control action:"wait"` for `args.seconds`; re-read to confirm `until` (e.g. key active on B).
  6. **Reading + asserting** — for every checkpoint: front the acting sim (`control action:"attach"`), `screenshot` both sims into the run dir as `cp<n>_A.png` / `cp<n>_B.png`, read the tree (`ui_describe_all` / `read_page`), evaluate the typed `assert` (or free-text `expect` search when no assert), and append a checkpoint object to `verdicts.json`. `PASS` = asserted true; `FAIL` = asserted false (record both screenshots); `EYE` = a `check:"eye"` step (visual — always flagged for Carl, never auto-PASS).
  7. **Run modes** — **unattended**: run every step with no pauses, then `node scripts/ab-rig/build-report.mjs <runDir>`. **interactive**: narrate each step in chat before and after, then pause at each checkpoint holding for **Go / Redo / Log `<note>` / Stop**; default pause at every checkpoint, with a switch to pause only on FAIL/EYE. A `Log <note>` attaches the note to that checkpoint's tile and collects into the end-of-run findings.
  8. **Findings discipline** — per the project rule, logged notes come back to Carl **in the conversation as session-stack items** (feeding `wb-session-stack`); they are **never** auto-filed as GitHub issues. Carl decides which get parked.
  9. **Device-truth carve-outs** — no camera, no Secure Enclave on sim: Mode-A live capture and the hardware-attested Enclave ceremony stay device-only and are permanent EYE / device sign-offs; blur coverage and melt naturalness are always EYE, never asserted.
  10. **Report + deep link** — after the run, deep-link Carl to the generated `report.html`.

  Then register both docs in the Library: add a `"Testing rigs"` group to `docs/library/library.json` (or append to the group that already holds the A-B design spec) with two items — `{ "file": "ios/testbench/ab-rig/RUNBOOK.md", "title": "A-B rig runbook", "desc": "How the orchestrator drives the two-sim automated A-B testing rig — setup, per-action MCP mapping, both run modes." }` and `{ "file": "ios/testbench/ab-rig/sequences/SCHEMA.md", "title": "A-B rig sequence schema", "desc": "The declarative flow-sequence file format the rig executes." }` — then rebuild with `python3 scripts/build-library.py`.

- [ ] Step 4: **MANUAL VERIFICATION** (manual read-through + a real JSON/build gate):
```bash
python3 -c "import json;json.load(open('/Users/chm/dev/myclick-a-b-automated-testing/docs/library/library.json'))" && echo "library.json parses"
python3 /Users/chm/dev/myclick-a-b-automated-testing/scripts/build-library.py && echo "library rebuilt"
grep -q "enableProvenance" /Users/chm/dev/myclick-a-b-automated-testing/ios/testbench/ab-rig/RUNBOOK.md \
  && grep -q "south flick" /Users/chm/dev/myclick-a-b-automated-testing/ios/testbench/ab-rig/RUNBOOK.md \
  && grep -q "does not end" -i /Users/chm/dev/myclick-a-b-automated-testing/ios/testbench/ab-rig/RUNBOOK.md \
  && echo "runbook covers the load-bearing points"
```
  PASS = `library.json` parses, the Library rebuilds without error and shows the two new entries, and the RUNBOOK contains the enableProvenance-before-readProvenance ordering, the coordinate-drag actuation for publish/keep/discard, and the "flags must not end in Rig/Repro/Probe" warning. Read the RUNBOOK end-to-end against the design spec's three flows.

- [ ] Step 5: Commit:
```bash
git add ios/testbench/ab-rig/RUNBOOK.md docs/library/library.json docs/library/index.html
git commit -m "docs(ab-rig): orchestrator runbook + Library registration" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Reconciliation tasks (added after the consistency critic)

These close the gaps the cross-section critic found that need *new* work (not just an override). Apply the header's R1–R12 to the existing group tasks as you execute them; the tasks below are the net-new pieces.

### Task B-R4: `-ABRekey` build action (A rotates the key via RPCs)

**Home:** feat/a-b-automated-testing
**Files:**
- Modify: `ios/MyClick/Dev/ABWorldBuilder.swift` (add the rekey path)
- Modify: `ios/MyClick/Dev/ABTestConfig.swift` (parse `-ABRekey`)
- Test: `ios/MyClickTests/ABTestConfigTests.swift`
**Interfaces:**
- Consumes: `ApiClient.removeMember(...)` and `ApiClient.rotateGroupKey(...)` (the existing `remove_member` / `rotate_group_key` RPC methods — confirm exact signatures in `ApiClient.swift` during implementation); `ABTestConfig` from Group B.
- Produces: when `-ABRekey` is present on the admin (A) sim, `ABWorldBuilder` removes the peer member and rotates the group key, so B loses the content key. This is the mechanism the re-key sequence drives; the *outcome* is asserted by the marker flip (R4/R7), not by a key-version hook.

- [ ] Step 1: Add a failing parser test that `ABTestConfig.parse(["-ABRekey"])` sets `rekey == true`.
- [ ] Step 2: Run it, expect FAIL (`rekey` unknown).
- [ ] Step 3: Add `let rekey: Bool` to `ABTestConfig` (parse presence of `-ABRekey`); add `runRekey()` to `ABWorldBuilder` calling `removeMember` then `rotateGroupKey` for `"AB Rig Click"`, idempotent; invoke it from the build entry when `config.rekey`.
- [ ] Step 4: Run the parser test, expect PASS. (The RPC path itself is verified live by the re-key sequence — a manual/driver check, stated as such.)
- [ ] Step 5: Commit: `feat(a-b-rig): -ABRekey admin action rotates the group key via RPCs`.

### Task C-R1: `stage-files.sh` — relay files between sim containers

**Home:** main
**Files:**
- Create: `scripts/ab-rig/stage-files.sh`
- Test: manual verification (below)
**Interfaces:**
- Consumes: `xcrun simctl get_app_container <udid> <bundleid> data`; the two booted sim UDIDs from `boot-two-sims.sh`.
- Produces: three operations the RUNBOOK (C7) calls — `push-enrol <A_udid> <portrait.jpg>` → A's `Documents/ab-rig/enrol/lauren.jpg`; `relay-handoff <A_udid> <B_udid>` → copies A's `Documents/ab-rig/handoff/invite.json` into B's same path; `push-fixture <B_udid> <IMG_1844.HEIC>` → B's `Documents/ab-rig/fixtures/`.

- [ ] Step 1: Write `stage-files.sh` with the three subcommands, resolving each container via `get_app_container`, `mkdir -p` the target subdir, and `cp` the file. `set -euo pipefail`; fail loud if a container or source file is missing.
- [ ] Step 2: `bash -n scripts/ab-rig/stage-files.sh` — expect exit 0 (syntax OK).
- [ ] Step 3: MANUAL VERIFICATION: with two sims booted and the dev app installed, run `scripts/ab-rig/stage-files.sh push-fixture <B_udid> ios/testbench/input/IMG_1844.HEIC`, then `xcrun simctl get_app_container <B_udid> <bundleid> data` and confirm `Documents/ab-rig/fixtures/IMG_1844.HEIC` exists. PASS = file present.
- [ ] Step 4: Commit: `feat(a-b-rig): stage-files.sh relays enrol/fixture/handoff between sim containers`.

### Task C-R2: Fixtures provenance + staged enrol portrait

**Home:** main (doc/provenance only — the biometric files themselves are gitignored and Carl-supplied)
**Files:**
- Create: `ios/testbench/ab-rig/FIXTURES.md`
**Interfaces:**
- Consumes: the bench roster-export workflow (`scripts/sync-bench-roster.sh` / Settings → Export roster); bench case 5 (`IMG_1844.HEIC`, `ground-truth/5.json`).
- Produces: a documented, reproducible provenance for the three Carl-supplied inputs so a fresh clone knows exactly what to stage and where — `fixtures/roster.json` (contains `lauren`), the `lauren` enrol portrait, and `input/IMG_1844.HEIC`.

- [ ] Step 1: Write `FIXTURES.md`: which files the rig needs, that they are gitignored biometric inputs, the exact export/sync commands to produce `roster.json`, where the lauren enrol portrait lives for `stage-files.sh push-enrol`, and that `IMG_1844.HEIC` is bench case 5 (lauren + stranger) already covered by `ground-truth/5.json`.
- [ ] Step 2: MANUAL VERIFICATION: follow FIXTURES.md end to end on this machine; confirm `roster.json` decodes with an `lauren` entry and `input/IMG_1844.HEIC` is present. PASS = both present and named as documented.
- [ ] Step 3: Commit: `docs(a-b-rig): FIXTURES.md — provenance for the rig's Carl-supplied biometric inputs`.
