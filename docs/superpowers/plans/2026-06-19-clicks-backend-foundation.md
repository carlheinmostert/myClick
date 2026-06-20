# Clicks Backend Foundation — Implementation Plan (Plan 1 of 4)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the server read foundation (`list_my_clicks`, `peek_invite`) and replace the forgeable stateless invite token with a durable, revocable, tracked invite — in one additive migration (`0016`), applied and verified on the Supabase staging branch.

**Architecture:** One additive, idempotent Postgres migration following the established "RPC door" pattern (deny-all RLS; enumerated `SECURITY DEFINER` RPCs; one `public.is_*` predicate guard per RPC; `set search_path = ''`; per-function `revoke/grant`). A new `public.invite` table makes invites durable; the invite row's own random `id` is the shareable token (unguessable, revocable, redemption-tracked). `create_invite`/`join_click` keep their existing signatures (`text`), so no iOS client signature change is needed — only the token's *content* changes (a uuid string instead of a base64 blob).

**Tech stack:** PostgreSQL (Supabase), `SECURITY DEFINER` plpgsql/sql RPCs, the Supabase MCP (`apply_migration`, `execute_sql`, `get_advisors`) for apply + verify. No new extensions. No iOS changes in this plan.

**Source spec:** [2026-06-19-clicks-see-create-invite-design.md](../specs/2026-06-19-clicks-see-create-invite-design.md) (§6 Backend additions, §7 invite mechanism, D3/D4).

---

## Scope (this plan)

**In:** the `invite` table; `list_my_clicks()`; `peek_invite(token)`; `create_invite` v2 (durable); `revoke_invite(token)`; `join_click` v2 (validates the durable invite, mints **active** membership per D4, tracks `used_count`). Applied + verified on the **staging Supabase branch** (`gjwsgizrruxhviuffhqj`).

**Out (later plans / HOLD):**
- `list_members` with member *names* — blocked on the **account-identity gap** (no obvious account display-name). Plan 1 returns a member *count* only; resolving member display is Plan 2 prep.
- All iOS work (ApiClient wrappers, screens) — Plans 2–4.
- Applying `0016` to **production** (`wmfunnzchykqkkeuqmev`) — a standing HOLD; this plan touches only the staging branch + the repo migration file.
- Single-use invites (`max_uses` enforcement is built but always created unlimited), admin-admits-members, inviter-name personalisation.

## Verification approach (read before starting)

There is **no SQL test harness** in this repo (no `supabase/tests/`, no pgTAP). The project's real verification method is: apply the migration to the staging branch via the Supabase MCP, run `get_advisors`, and confirm structure via `information_schema`/`pg_catalog`. Full behavioral happy-path proof (which needs an authenticated principal) folds into **Plan 2** (app-driven against the staging branch) and on-device — because impersonating an account in pure SQL requires seeding `auth.users` + `account` rows, which the staging branch does not have.

So each task's "test" is: a concrete `execute_sql` / advisor check that is **runnable now** (structural + security posture). Expected advisor state after apply: RLS enabled on `public.invite`; **zero** `function_search_path_mutable` findings; the `authenticated_security_definer_function_executable` WARN on every public RPC is **expected** (the intended posture), not a defect.

**TDD shape for SQL:** for each object — (1) write the structural check, (2) run it and confirm it FAILS (object absent), (3) write + `execute_sql` the DDL on the staging branch, (4) re-run the check and confirm it PASSES. Objects are built incrementally on the branch via `execute_sql`; **Task 7 consolidates everything into the `0016` migration file and applies it as a named migration** (idempotent — `create table if not exists` + `create or replace`, so re-applying over the piecemeal objects is a no-op).

All DDL below is schema-qualified, `set search_path = ''`, and ends with the per-function `revoke/grant` block + a `comment on function` — match the house style exactly (see `supabase/migrations/0007`).

---

## File structure

- **Create:** `supabase/migrations/0016_clicks_read_and_durable_invite.sql` — the entire migration (invite table + RLS + the 5 RPCs + grants/comments). One file, one responsibility (the Clicks read+invite foundation).
- **No other files** change in this plan. (iOS `ApiClient`/`ApiTypes` additions for the new read RPCs are Plan 2; `create_invite`/`join_click` wrappers already exist and are unchanged.)

Work happens on a feature branch off `staging`: `feat/clicks-backend-foundation`. The migration file is committed there; it merges to `staging` via the normal flow (Plan-level, after verification). The plan **doc** itself is already on `main`.

---

## Task 0: Branch + confirm the staging branch baseline

**Files:** none (environment setup).

- [ ] **Step 1: Create the feature branch off origin/staging**

```bash
cd /Users/chm/dev/myClick
git fetch origin
git worktree add -b feat/clicks-backend-foundation .claude/worktrees/clicks-backend origin/staging
```

- [ ] **Step 2: Confirm the staging Supabase branch is at 0015 (the reconciled baseline)**

Via the Supabase MCP, `list_migrations` on project `gjwsgizrruxhviuffhqj`. Expected: the latest is `store_embedding_base64_decode` (the `0015`-equivalent). If `0016`/`clicks_read_and_durable_invite` already exists, STOP — it was applied; reconcile instead of re-creating.

- [ ] **Step 3: Confirm the current (forgeable) invite path exists, so the replacement is a true upgrade**

`execute_sql` on `gjwsgizrruxhviuffhqj`:

```sql
select proname, pg_get_function_identity_arguments(p.oid) as args
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and proname in ('create_invite','join_click')
order by proname;
```

Expected: `create_invite(p_click_id uuid, p_expiry timestamp with time zone)` and `join_click(p_invite_token text)` both present (the stateless versions we will replace).

---

## Task 1: The `invite` table (durable, revocable, tracked)

**Files:** Modify (incrementally on the branch DB): `public.invite`. Final home: `supabase/migrations/0016_clicks_read_and_durable_invite.sql`.

- [ ] **Step 1: Write the structural check (the "failing test")**

`execute_sql` on `gjwsgizrruxhviuffhqj`:

```sql
select count(*) as has_table
from information_schema.tables
where table_schema = 'public' and table_name = 'invite';
```

- [ ] **Step 2: Run it — expect FAIL (0)**

Expected output: `has_table = 0` (the table does not exist yet).

- [ ] **Step 3: Create the table + deny-all RLS (the invite id IS the token)**

`execute_sql` on `gjwsgizrruxhviuffhqj`:

```sql
create table if not exists public.invite (
    -- The id is the shareable invite token: a random, unguessable uuid. The
    -- holder presents it to peek_invite / join_click; revoke_invite kills it.
    id          uuid primary key default gen_random_uuid(),
    click_id    uuid not null references public.click (id) on delete cascade,
    created_by  uuid not null references public.account (id) on delete cascade,
    expiry      timestamptz not null,
    -- null = unlimited (reusable). Reserved for the later single-use option;
    -- join_click already enforces it when non-null.
    max_uses    integer,
    used_count  integer not null default 0,
    -- null = live; revoke_invite stamps it.
    revoked_at  timestamptz,
    created_at  timestamptz not null default now()
);

create index if not exists invite_click_idx on public.invite (click_id);

-- Deny-all RLS with no policies — access only via the SECURITY DEFINER RPCs,
-- matching every other table (data-model.md §2 / §8.1).
alter table public.invite enable row level security;
```

- [ ] **Step 4: Re-run the check — expect PASS (1) + confirm RLS + columns**

```sql
select
  (select count(*) from information_schema.tables
     where table_schema='public' and table_name='invite') as has_table,
  (select relrowsecurity from pg_class where oid='public.invite'::regclass) as rls_enabled,
  (select count(*) from pg_policies where schemaname='public' and tablename='invite') as policy_count;
```

Expected: `has_table = 1`, `rls_enabled = true`, `policy_count = 0` (deny-all, no policies).

---

## Task 2: `list_my_clicks()` — the keystone read

**Files:** `public.list_my_clicks` (→ `0016`).

- [ ] **Step 1: Write the structural check**

```sql
select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname='list_my_clicks';
```

- [ ] **Step 2: Run it — expect FAIL (0).**

- [ ] **Step 3: Create the function**

```sql
create or replace function public.list_my_clicks()
returns table (
    click_id     uuid,
    name         text,
    category     public.click_category,
    can_capture  boolean,
    is_admin     boolean,
    state        public.membership_state,
    member_count integer
)
language sql
stable
security definer
set search_path = ''
as $$
    select c.id,
           c.name,
           c.category,
           m.can_capture,
           m.is_admin,
           m.state,
           (select count(*)::integer
              from public.membership mm
             where mm.click_id = c.id and mm.state = 'active') as member_count
    from public.membership m
    join public.click c on c.id = m.click_id
    where m.account_id = auth.uid()
      and m.state in ('active', 'pending')
      and c.archived_at is null
    order by c.created_at;
$$;

comment on function public.list_my_clicks() is
    'data-model.md §7.4 — lists the caller''s Clicks (active+pending memberships) with role + member count. The server-side replacement for the device-local activeClickID stamp.';

revoke execute on function public.list_my_clicks() from public, anon;
grant  execute on function public.list_my_clicks() to authenticated;
```

- [ ] **Step 4: Re-run the check — expect PASS (1) + confirm the return shape**

```sql
select pg_get_function_result(p.oid) as result_columns
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname='list_my_clicks';
```

Expected: a `TABLE(click_id uuid, name text, category click_category, can_capture boolean, is_admin boolean, state membership_state, member_count integer)`. (Behavioral proof — that it returns exactly the caller's Clicks — is Plan 2, app-driven with a signed-in account.)

---

## Task 3: `peek_invite(token)` — the join-screen preview (Click name only)

**Files:** `public.peek_invite` (→ `0016`).

- [ ] **Step 1: Structural check**

```sql
select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname='peek_invite';
```

- [ ] **Step 2: Run — expect FAIL (0).**

- [ ] **Step 3: Create the function (callable by a not-yet-member; returns empty if the invite is invalid/expired/revoked/used-up)**

```sql
create or replace function public.peek_invite(p_invite_token text)
returns table (
    click_id      uuid,
    click_name    text,
    click_category public.click_category,
    member_count  integer
)
language sql
stable
security definer
set search_path = ''
as $$
    -- No is_member guard: the invitee is not a member yet. A valid, live,
    -- unrevoked, not-used-up invite token is the authorisation. Returns no rows
    -- when the token is invalid — the client shows "this invite is no longer
    -- valid" on an empty result.
    select c.id,
           c.name,
           c.category,
           (select count(*)::integer
              from public.membership m
             where m.click_id = c.id and m.state = 'active') as member_count
    from public.invite i
    join public.click c on c.id = i.click_id
    where i.id = p_invite_token::uuid
      and i.revoked_at is null
      and i.expiry >= now()
      and (i.max_uses is null or i.used_count < i.max_uses)
      and c.archived_at is null;
$$;

comment on function public.peek_invite(text) is
    'data-model.md §7.4 — previews the Click behind an invite token (name/category/member count) for the join screen, without joining. Empty result = invalid/expired/revoked invite.';

revoke execute on function public.peek_invite(text) from public, anon;
grant  execute on function public.peek_invite(text) to authenticated;
```

- [ ] **Step 4: Re-run — expect PASS (1).** (The client always passes a well-formed uuid parsed from the deep link; a malformed token raises on cast, which is an acceptable "invalid invite" failure.)

---

## Task 4: `create_invite` v2 — durable (same signature, new body)

**Files:** `public.create_invite` (→ `0016`). Signature `(uuid, timestamptz) returns text` is **unchanged**, so `create or replace` (no drop) and the iOS `createInvite` wrapper needs no change.

- [ ] **Step 1: Confirm the current body is the stateless one (so the replace is the upgrade)**

```sql
select pg_get_functiondef('public.create_invite(uuid, timestamptz)'::regprocedure) like '%base64%' as is_stateless;
```

Expected: `is_stateless = true` (the current body base64-encodes `<click_id>.<expiry>`).

- [ ] **Step 2: Replace with the durable version (inserts an invite row, returns its id as the token)**

```sql
create or replace function public.create_invite(
    p_click_id uuid,
    p_expiry   timestamptz default (now() + interval '7 days')
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_token uuid;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'create_invite: caller is not an admin of %', p_click_id;
    end if;
    insert into public.invite (click_id, created_by, expiry)
    values (p_click_id, auth.uid(), p_expiry)
    returning id into v_token;
    return v_token::text;
end;
$$;

comment on function public.create_invite(uuid, timestamptz) is
    'data-model.md §7.4 — mints a durable, revocable invite (is_admin-gated); returns the invite id as the shareable token. Replaces the stateless forgeable token.';

revoke execute on function public.create_invite(uuid, timestamptz) from public, anon;
grant  execute on function public.create_invite(uuid, timestamptz) to authenticated;
```

- [ ] **Step 3: Confirm the body is now durable**

```sql
select pg_get_functiondef('public.create_invite(uuid, timestamptz)'::regprocedure) like '%insert into public.invite%' as is_durable;
```

Expected: `is_durable = true`.

---

## Task 5: `revoke_invite(token)` — admin kills an invite

**Files:** `public.revoke_invite` (→ `0016`).

- [ ] **Step 1: Structural check — expect FAIL (0)**

```sql
select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname='revoke_invite';
```

- [ ] **Step 2: Create the function (admin-gated on the invite's Click; idempotent)**

```sql
create or replace function public.revoke_invite(p_invite_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id uuid;
begin
    select click_id into v_click_id
      from public.invite
     where id = p_invite_token::uuid;
    if not found then
        raise exception 'revoke_invite: invalid invite';
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'revoke_invite: caller is not an admin of %', v_click_id;
    end if;
    update public.invite
       set revoked_at = now()
     where id = p_invite_token::uuid
       and revoked_at is null;  -- idempotent: re-revoke is a no-op
end;
$$;

comment on function public.revoke_invite(text) is
    'data-model.md §7.4 — revokes an invite (is_admin-gated; idempotent). A revoked invite fails peek_invite and join_click.';

revoke execute on function public.revoke_invite(text) from public, anon;
grant  execute on function public.revoke_invite(text) to authenticated;
```

- [ ] **Step 3: Re-run the structural check — expect PASS (1).**

---

## Task 6: `join_click` v2 — validate the durable invite, mint **active** membership, track usage

**Files:** `public.join_click` (→ `0016`). Signature `(text) returns uuid` **unchanged** (the iOS `joinClick` wrapper is untouched; only the token content changed).

- [ ] **Step 1: Confirm the current body is the decode-any-token one**

```sql
select pg_get_functiondef('public.join_click(text)'::regprocedure) like '%split_part%' as is_stateless;
```

Expected: `is_stateless = true` (it currently `split_part`s a base64 blob — the forgeable path).

- [ ] **Step 2: Replace with the durable-invite version**

```sql
create or replace function public.join_click(p_invite_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id    uuid := auth.uid();
    v_invite        public.invite%rowtype;
    v_membership_id uuid;
    v_inserted      boolean;
begin
    if v_account_id is null then
        raise exception 'join_click: no authenticated principal';
    end if;

    select * into v_invite from public.invite where id = p_invite_token::uuid;
    if not found then
        raise exception 'join_click: invalid invite';
    end if;
    if v_invite.revoked_at is not null then
        raise exception 'join_click: invite revoked';
    end if;
    if v_invite.expiry < now() then
        raise exception 'join_click: invite expired';
    end if;
    if v_invite.max_uses is not null and v_invite.used_count >= v_invite.max_uses then
        raise exception 'join_click: invite fully used';
    end if;
    if not exists (
        select 1 from public.click c
         where c.id = v_invite.click_id and c.archived_at is null
    ) then
        raise exception 'join_click: click % not found or archived', v_invite.click_id;
    end if;

    -- Mint membership ACTIVE on a fresh join (D4 — no admin-admit gate this slice).
    -- A voluntary leaver ('left') re-joining is reactivated; an admin-removed
    -- ('removed') member stays removed (cannot self-rejoin); 'active'/'pending'
    -- are left unchanged (idempotent).
    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_account_id, v_invite.click_id, false, false, 'active')
    on conflict (account_id, click_id) do update
        set state = case
                      when public.membership.state = 'left' then 'active'
                      else public.membership.state
                    end
    returning id, (xmax = 0) into v_membership_id, v_inserted;

    -- Count a redemption only on a genuinely new membership (xmax = 0 ⇒ INSERT).
    if v_inserted then
        update public.invite set used_count = used_count + 1 where id = v_invite.id;
    end if;

    return v_membership_id;
end;
$$;

comment on function public.join_click(text) is
    'data-model.md §7.4 — joins a Click via a durable invite token; mints an ACTIVE membership (idempotent; left→reactivated, removed→stays removed) and increments the invite''s used_count on a new join.';

revoke execute on function public.join_click(text) from public, anon;
grant  execute on function public.join_click(text) to authenticated;
```

- [ ] **Step 3: Confirm the body now reads the durable invite + mints active**

```sql
select
  pg_get_functiondef('public.join_click(text)'::regprocedure) like '%from public.invite%' as reads_invite,
  pg_get_functiondef('public.join_click(text)'::regprocedure) like '%''active''%'        as mints_active;
```

Expected: both `true`.

---

## Task 7: Consolidate into the `0016` migration, apply as a named migration, advisors, commit

**Files:** Create `supabase/migrations/0016_clicks_read_and_durable_invite.sql` (in the `feat/clicks-backend-foundation` worktree).

- [ ] **Step 1: Write the migration file** — a single file containing, in order: the header comment (match the `0007` style, referencing data-model.md §7.4), then the `create table if not exists public.invite ...` + index + `enable row level security`, then the five functions (`list_my_clicks`, `peek_invite`, `create_invite`, `revoke_invite`, `join_click`) each followed by its `comment on function` and `revoke/grant` block — exactly the DDL from Tasks 1–6. Everything is idempotent (`if not exists` / `create or replace`), so applying it over the objects already created piecemeal on the branch is a safe no-op.

- [ ] **Step 2: Apply it as a named migration to the staging branch**

Via the Supabase MCP `apply_migration` on project `gjwsgizrruxhviuffhqj`, name `clicks_read_and_durable_invite`, query = the file contents. Expected: `{"success": true}`.

- [ ] **Step 3: Run advisors — expect a clean security posture**

Via the Supabase MCP `get_advisors` (type `security`, then `performance`) on `gjwsgizrruxhviuffhqj`. Expected:
- `public.invite` does **not** appear as an exposed/unprotected table (RLS enabled, no policies).
- **No** `function_search_path_mutable` finding for any of the five new functions.
- The `authenticated_security_definer_function_executable` WARN on the new RPCs is **expected** (the intended posture) — not a failure.

If any new function shows `function_search_path_mutable`, it is missing `set search_path = ''` — fix and re-apply.

- [ ] **Step 4: Final structural sweep (all five functions + the table, one query)**

```sql
select
  (select count(*) from information_schema.tables where table_schema='public' and table_name='invite') as invite_table,
  (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
     where n.nspname='public' and p.proname in
       ('list_my_clicks','peek_invite','create_invite','revoke_invite','join_click')) as fn_count;
```

Expected: `invite_table = 1`, `fn_count = 5`.

- [ ] **Step 5: Commit the migration file**

```bash
cd /Users/chm/dev/myClick/.claude/worktrees/clicks-backend
git add supabase/migrations/0016_clicks_read_and_durable_invite.sql
git commit -m "feat(clicks): backend read foundation + durable invite (0016)

list_my_clicks + peek_invite reads; durable revocable tracked invite (invite
table; create_invite/join_click rewritten to use it; revoke_invite). join_click
now mints ACTIVE membership (D4) and tracks used_count. Applied + advisor-clean
on the staging Supabase branch. Signatures of create_invite/join_click unchanged
(no iOS client change). Production apply is held (staging branch only).

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

(Pushing the branch + the staging-line merge is handled at execution time per the standard flow; **do not** apply `0016` to production — that is a standing HOLD.)

---

## Self-review (spec coverage)

- **Spec §6 read foundation** → `list_my_clicks` (Task 2). `list_members` is explicitly deferred (account-identity gap) and recorded below.
- **Spec §6 durable invite** → `invite` table (Task 1), `create_invite` v2 (Task 4), `revoke_invite` (Task 5), `join_click` v2 (Task 6). `peek_invite` (Task 3) covers the join-screen preview.
- **Spec D3 (reusable, revocable, expiry; single-use later)** → `max_uses` null = reusable; `revoked_at`; `expiry`; `used_count` tracked; single-use deferred (enforcement present, always created unlimited).
- **Spec D4 (join → active member)** → `join_click` mints `active`.
- **No placeholders / type consistency:** every RPC has complete SQL; the token is consistently the invite `id` as `text` across `create_invite`/`peek_invite`/`revoke_invite`/`join_click`; `member_count` is `integer` everywhere.

## Hand-off to Plan 2 (what this unblocks / leaves open)

- **Plan 2 (iOS browse)** adds the Swift wrappers (`listMyClicks`, `peekInvite`, `revokeInvite`) + Codable row types in `ApiTypes.swift` (row CodingKeys map to bare column names — `click_id`, `member_count`, …), and the Clicks list / create / detail screens. `createClick`, `createInvite`, `joinClick` wrappers already exist and are unchanged.
- **Account-identity gap (resolve before the member-list UI):** there is no account display-name, so "who's in the Click" by name is unsolved. Options to decide in Plan 2 prep: show members by their self-enrolled person name (many parents won't have one) / add an account display-name / show count + roles only for v1. Plan 1 deliberately ships `member_count` only.
- **Production apply of `0016`** travels with the eventual staging→production promotion (HOLD).
