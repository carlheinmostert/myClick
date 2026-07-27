# Organisation Portal Slice 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the Organisation as a first-class commercial entity — its membership, its seats, its shared Flow pool, school-sponsored parent receive licences, and the salesperson commission ledger — as data model and RPC surface only, exercised by SQL tests.

**Architecture:** Everything lands in Postgres behind `SECURITY DEFINER` RPCs. Tables, columns, types, indexes, policies and backfills go in numbered migrations; every function is edited in place as a canonical file under `supabase/schema/functions/` per [ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md). The organisation sits entirely outside the encryption boundary — no group key, no ciphertext, no Click relationship. Seats reuse the existing `licence` entity rather than a parallel one. The Flow pool hangs off the existing `_flow_debit` seam, so the delivery hot path is not touched.

**Tech Stack:** Postgres 15 (Supabase), plpgsql, plain transactional psql test scripts with `assert` and a `pg_temp.become()` impersonation helper. No pgTAP in this repo.

## Global Constraints

- **Migration ordinals are allocated explicitly:** 0099, 0100, 0101, 0102, 0103. If tasks are fanned out to parallel agents, each agent uses only the ordinal named in its task — never "the next free one".
- **Functions are never changed by a migration.** Edit the canonical file in `supabase/schema/functions/` in place ([ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md)). Rebuild from the true-latest definition, never a stale one.
- **Every NEW function file must be registered in `supabase/config.toml` under `[db.seed] sql_paths`.** That list is explicit and ordered — it is not a glob. A function file that is not listed simply does not exist after `supabase db reset`, and its task's test will fail with "function does not exist" even though the file is correct. The list has two groups, in this order: all `language plpgsql` files first, then all `language sql` files, each group alphabetical. Add each new file to the right group.
- **One deliberate exception to alphabetical order.** `is_organisation_admin.sql` is `language sql` and is called by `is_licence_owner.sql`, which is also `language sql`. SQL-language functions resolve their references at creation time, and alphabetically `is_licence_owner` sorts before `is_organisation_admin` — which would fail at apply time. `is_organisation_admin.sql` must therefore be listed **immediately before** `is_licence_owner.sql` in the SQL group, with a comment on the line saying why. This is the topological-sort case ADR-0050 §2.4 anticipated. `language plpgsql` functions resolve at runtime and are unaffected.
- **Every table is deny-all:** `enable row level security`, no policies, `revoke all ... from anon, authenticated`.
- **Every function** is `security definer`, `set search_path = ''`, fully schema-qualified, with `revoke execute ... from public, anon` and `grant execute ... to authenticated` — except operator-only functions, which are granted to nobody.
- **Idempotent and state-stamped.** No exception-driven control flow. Re-calling an RPC with the same inputs is a safe no-op.
- **No emojis** in code, comments, or commit messages.
- **Branch:** `feat/org-portal`, based on `staging`, merging back to `staging`. Migrations are additive and idempotent.
- **Spelling:** `organisation` in SQL identifiers, comments and docs, matching the existing `licence` / `recognise` forms.
- **Test command** for every task, from the repo root:
  ```
  supabase db reset
  psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/<file>.test.sql
  ```
  A passing test prints its own `NOTICE` lines and ends with `ROLLBACK`. A failing `assert` aborts with `ERROR: assertion failed`.

## Corrections to the design document

Three things were found while reading the code that the design document got wrong. They make slice 1 smaller, and the plan below is built on the corrected picture. The design doc and ADR-0055 need amending to match.

1. **The sponsored-receive enum value already exists.** `stream_entitlement_source` already contains `school_sponsored`, and the table already carries a `sponsoring_click_id`. No new enum value is needed — only a new `sponsoring_organisation_id` column. The existing `sponsoring_click_id` stays unused.
2. **The delivery gate does not change.** Migration 0076 already added the Flow meter, and it debits through `_flow_debit(account, bytes)` — a deliberately stable seam whose own comment says the pricing implementation can back it "without touching the hot path". The organisation pool is therefore implemented *inside* `_flow_debit`, and `fetch_stream_blob_ciphertext` is not edited at all. This removes the riskiest item named in the design.
3. **`flow_usage_period` already exists** as a per-account, per-month byte rollup. The organisation pool is a sibling table, not a replacement.

## One scope note the design document glosses over

The design describes an `org_invitation` table keyed on an email address. This plan does **not** build it, and the difference matters when you read the tasks.

Slice 1 invites an **existing account by id**. That is fully testable without an email provider, and it is the correct foundation. But a school inviting a parent who has never installed myClick cannot be expressed by it — there is no account to point at yet. Email-keyed invitations, the token, and the delivery are slice 2, and they will wrap this membership machinery rather than replace it: the token resolves to an email, the recipient signs in or creates an account, and the existing `invite_organisation_member` and `accept_organisation_invitation` pair does the rest.

Nothing in slice 1 needs redesigning to accommodate that. It is called out here so nobody reads Task 2 and concludes the invitation story is finished.

---

### Task 1: Organisation and membership tables

**Files:**
- Create: `supabase/migrations/0099_organisation_foundation.sql`
- Create: `supabase/schema/functions/is_organisation_admin.sql`
- Create: `supabase/schema/functions/create_organisation.sql`
- Test: `supabase/tests/0099_organisation_foundation.test.sql`

**Interfaces:**
- Consumes: `public.account(id)` and `public.create_account(text)` from the existing schema.
- Produces:
  - `public.organisation` table with columns `id, name, billing_email, discount_percent, salesperson_account_id, state, created_at, created_by`
  - `public.organisation_membership` table with columns `organisation_id, account_id, role, state, invited_at, accepted_at, removed_at`
  - `public.organisation_state` enum: `active | suspended | closed`
  - `public.organisation_role` enum: `admin | member`
  - `public.organisation_member_state` enum: `invited | active | removed`
  - `public.is_organisation_admin(p_organisation_id uuid) returns boolean`
  - `public.create_organisation(p_name text, p_billing_email text) returns uuid`

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0099_organisation_foundation.test.sql`:

```sql
-- 0099_organisation_foundation.test.sql
--
-- Contract under test:
--   A. create_organisation mints the organisation AND the caller's admin membership.
--   B. is_organisation_admin is true for the creator, false for a stranger.
--   C. The tables are deny-all: authenticated has no direct select.
--   D. create_organisation is self-scoped: an unauthenticated caller raises.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_a       uuid := gen_random_uuid();
    v_b       uuid := gen_random_uuid();
    v_org     uuid;
    v_role    public.organisation_role;
    v_state   public.organisation_member_state;
    v_raised  boolean := false;
begin
    insert into auth.users (id, email) values
        (v_a, 'org-a@test.local'), (v_b, 'org-b@test.local');
    perform pg_temp.become(v_a); perform public.create_account('org-a@test.local');
    perform pg_temp.become(v_b); perform public.create_account('org-b@test.local');

    -- A. Creation mints the org and the creator's admin membership.
    perform pg_temp.become(v_a);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    assert v_org is not null, 'A: create_organisation returned null';

    select m.role, m.state into v_role, v_state
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_a;
    assert v_role = 'admin', 'A: creator is not admin';
    assert v_state = 'active', 'A: creator membership is not active';

    -- B. Admin predicate.
    perform pg_temp.become(v_a);
    assert public.is_organisation_admin(v_org), 'B: creator not seen as admin';
    perform pg_temp.become(v_b);
    assert not public.is_organisation_admin(v_org), 'B: stranger seen as admin';

    -- C. Deny-all.
    assert not has_table_privilege('authenticated', 'public.organisation', 'SELECT'),
        'C: authenticated can select organisation directly';
    assert not has_table_privilege('authenticated', 'public.organisation_membership', 'SELECT'),
        'C: authenticated can select organisation_membership directly';

    -- D. No principal -> raise.
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claims', '', true);
    begin
        perform public.create_organisation('Nobody', 'n@test.local');
    exception when others then
        v_raised := true;
    end;
    assert v_raised, 'D: create_organisation did not raise without a principal';

    raise notice '0099 organisation foundation: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```
supabase db reset
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0099_organisation_foundation.test.sql
```
Expected: FAIL with `type "public.organisation_role" does not exist`.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0099_organisation_foundation.sql`:

```sql
-- 0099_organisation_foundation.sql
--
-- ADR-0055 — the Organisation is a commercial entity OUTSIDE the encryption
-- boundary. It holds no group key, no ciphertext, no roster, no premises, and
-- has no relationship to any Click. The server reads it in full because it must
-- invoice against it.
--
-- Tables only; the functions live in supabase/schema/functions (ADR-0050).

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'organisation_state'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.organisation_state as enum ('active', 'suspended', 'closed');
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'organisation_role'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.organisation_role as enum ('admin', 'member');
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'organisation_member_state'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.organisation_member_state as enum ('invited', 'active', 'removed');
  end if;
end $$;

create table if not exists public.organisation (
    id                     uuid primary key default gen_random_uuid(),
    -- A business name, not PII of a child. The server needs it to invoice.
    name                   text not null,
    billing_email          text not null,
    -- Operator-set only (set_organisation_discount, granted to nobody).
    discount_percent       numeric(5,2) not null default 0,
    salesperson_account_id uuid references public.account (id) on delete set null,
    state                  public.organisation_state not null default 'active',
    created_by             uuid references public.account (id) on delete set null,
    created_at             timestamptz not null default now(),
    constraint organisation_discount_range check (discount_percent >= 0 and discount_percent <= 100)
);

create index if not exists organisation_salesperson_idx
    on public.organisation (salesperson_account_id);

create table if not exists public.organisation_membership (
    organisation_id uuid not null references public.organisation (id) on delete cascade,
    account_id      uuid not null references public.account (id) on delete cascade,
    role            public.organisation_role not null default 'member',
    state           public.organisation_member_state not null default 'invited',
    invited_at      timestamptz not null default now(),
    accepted_at     timestamptz,
    removed_at      timestamptz,
    primary key (organisation_id, account_id)
);

create index if not exists organisation_membership_account_idx
    on public.organisation_membership (account_id);

alter table public.organisation            enable row level security;
alter table public.organisation_membership enable row level security;
revoke all on public.organisation            from anon, authenticated;
revoke all on public.organisation_membership from anon, authenticated;

comment on table public.organisation is
    'ADR-0055 — commercial entity outside the encryption boundary. Owns subscriptions, pools Flow, may sponsor receive licences. Never a Click; holds no key and no ciphertext.';
comment on table public.organisation_membership is
    'ADR-0055 — who belongs to an organisation and in what role. Carries no cryptographic meaning; holding a seat is a separate fact (public.licence).';
```

- [ ] **Step 4: Write the admin predicate**

Create `supabase/schema/functions/is_organisation_admin.sql`:

```sql
-- public.is_organisation_admin
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE (ADR-0050). Do NOT add a migration to change it.

-- ---------------------------------------------------------------------------
-- is_organisation_admin(organisation_id) — is the caller an ACTIVE admin of it?
-- Gates every organisation-scoped write. An 'invited' or 'removed' membership
-- never admits, whatever its role.
-- ---------------------------------------------------------------------------
create or replace function public.is_organisation_admin(p_organisation_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.organisation_membership m
        where m.organisation_id = p_organisation_id
          and m.account_id = auth.uid()
          and m.role = 'admin'
          and m.state = 'active'
    );
$$;

comment on function public.is_organisation_admin(uuid) is
    'ADR-0055 — true when the caller is an active admin of the organisation. The gate for every organisation-scoped write.';

revoke execute on function public.is_organisation_admin(uuid) from public, anon;
grant execute on function public.is_organisation_admin(uuid)  to authenticated;
```

- [ ] **Step 5: Write create_organisation**

Create `supabase/schema/functions/create_organisation.sql`:

```sql
-- public.create_organisation
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE (ADR-0050). Do NOT add a migration to change it.

-- ---------------------------------------------------------------------------
-- create_organisation(name, billing_email) -> organisation id
-- Self-scoped: the caller becomes the organisation's first ACTIVE admin, by
-- construction. Not gated on the salesperson flag — a salesperson opening an
-- organisation and an operator doing it are the same act.
-- ---------------------------------------------------------------------------
create or replace function public.create_organisation(
    p_name          text,
    p_billing_email text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account uuid := auth.uid();
    v_org     uuid;
begin
    if v_account is null then
        raise exception 'create_organisation: no authenticated principal';
    end if;
    if p_name is null or btrim(p_name) = '' then
        raise exception 'create_organisation: name must be non-empty';
    end if;
    if p_billing_email is null or btrim(p_billing_email) = '' then
        raise exception 'create_organisation: billing_email must be non-empty';
    end if;

    insert into public.organisation (name, billing_email, created_by)
    values (btrim(p_name), btrim(p_billing_email), v_account)
    returning id into v_org;

    insert into public.organisation_membership
        (organisation_id, account_id, role, state, accepted_at)
    values
        (v_org, v_account, 'admin', 'active', now());

    perform public._audit_append(
        null, 'organisation.created', 'organisation', v_org,
        jsonb_build_object('name', btrim(p_name))
    );

    return v_org;
end;
$$;

comment on function public.create_organisation(text, text) is
    'ADR-0055 — mints an organisation and the caller''s active admin membership. Self-scoped.';

revoke execute on function public.create_organisation(text, text) from public, anon;
grant execute on function public.create_organisation(text, text)  to authenticated;
```

- [ ] **Step 6: Register both function files in `supabase/config.toml`**

In the `[db.seed] sql_paths` list, add `create_organisation.sql` to the **plpgsql group** in alphabetical position (between `create_invite.sql` and `create_person.sql`):

```toml
  "./schema/functions/create_organisation.sql",
```

Then add `is_organisation_admin.sql` to the **SQL group**, deliberately out of alphabetical order — immediately **before** `is_licence_owner.sql`, which calls it:

```toml
  # is_organisation_admin must precede is_licence_owner: both are language sql,
  # and a SQL function resolves its references at creation time.
  "./schema/functions/is_organisation_admin.sql",
  "./schema/functions/is_licence_owner.sql",
```

- [ ] **Step 7: Run the test to verify it passes**

```
supabase db reset
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0099_organisation_foundation.test.sql
```
Expected: PASS, ending with `NOTICE: 0099 organisation foundation: all assertions passed`.

- [ ] **Step 8: Commit**

```bash
git add supabase/config.toml supabase/migrations/0099_organisation_foundation.sql supabase/schema/functions/is_organisation_admin.sql supabase/schema/functions/create_organisation.sql supabase/tests/0099_organisation_foundation.test.sql
git commit -m "feat(org): organisation and membership tables, admin predicate, create_organisation"
```

---

### Task 2: Organisation membership RPCs

**Files:**
- Create: `supabase/schema/functions/invite_organisation_member.sql`
- Create: `supabase/schema/functions/accept_organisation_invitation.sql`
- Create: `supabase/schema/functions/set_organisation_role.sql`
- Create: `supabase/schema/functions/remove_organisation_member.sql`
- Create: `supabase/schema/functions/list_organisation_members.sql`
- Test: `supabase/tests/0099b_organisation_membership.test.sql`

**Interfaces:**
- Consumes: `public.is_organisation_admin(uuid)`, `public.organisation_membership` from Task 1.
- Produces:
  - `public.invite_organisation_member(p_organisation_id uuid, p_account_id uuid, p_role public.organisation_role) returns void`
  - `public.accept_organisation_invitation(p_organisation_id uuid) returns void`
  - `public.set_organisation_role(p_organisation_id uuid, p_account_id uuid, p_role public.organisation_role) returns void`
  - `public.remove_organisation_member(p_organisation_id uuid, p_account_id uuid) returns void`
  - `public.list_organisation_members(p_organisation_id uuid) returns table(account_id uuid, role public.organisation_role, state public.organisation_member_state, invited_at timestamptz, accepted_at timestamptz)`

Invitation is two-sided by construction: an admin invites, and only the invitee can accept. This mirrors the propose-and-accept discipline used everywhere a person is dropped into a role.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0099b_organisation_membership.test.sql`:

```sql
-- 0099b_organisation_membership.test.sql
--
-- Contract under test:
--   A. An admin invites; the row lands 'invited', not 'active'.
--   B. A THIRD PARTY cannot accept somebody else's invitation.
--   C. The invitee accepts; state -> 'active', accepted_at set.
--   D. A non-admin cannot invite.
--   E. Removal stamps 'removed' and strips the admin predicate.
--   F. list_organisation_members is admin-gated: a stranger gets zero rows.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_staff  uuid := gen_random_uuid();
    v_other  uuid := gen_random_uuid();
    v_org    uuid;
    v_state  public.organisation_member_state;
    v_acc    timestamptz;
    v_n      int;
    v_raised boolean;
begin
    insert into auth.users (id, email) values
        (v_admin, 'm-admin@test.local'),
        (v_staff, 'm-staff@test.local'),
        (v_other, 'm-other@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('m-admin@test.local');
    perform pg_temp.become(v_staff); perform public.create_account('m-staff@test.local');
    perform pg_temp.become(v_other); perform public.create_account('m-other@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');

    -- A. Invite lands as 'invited'.
    perform public.invite_organisation_member(v_org, v_staff, 'member');
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_state = 'invited', 'A: invited member is not in invited state';

    -- B. A third party cannot accept for them.
    perform pg_temp.become(v_other);
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_org);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'B: a non-invitee accepted an invitation';
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_state = 'invited', 'B: third-party accept mutated the invitee row';

    -- C. The invitee accepts.
    perform pg_temp.become(v_staff);
    perform public.accept_organisation_invitation(v_org);
    select m.state, m.accepted_at into v_state, v_acc
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_state = 'active', 'C: accept did not activate the membership';
    assert v_acc is not null, 'C: accepted_at not stamped';

    -- D. A non-admin cannot invite.
    perform pg_temp.become(v_staff);
    v_raised := false;
    begin
        perform public.invite_organisation_member(v_org, v_other, 'member');
    exception when others then v_raised := true;
    end;
    assert v_raised, 'D: a plain member invited somebody';

    -- E. Removal.
    perform pg_temp.become(v_admin);
    perform public.remove_organisation_member(v_org, v_staff);
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_state = 'removed', 'E: removal did not stamp removed';
    perform pg_temp.become(v_staff);
    assert not public.is_organisation_admin(v_org), 'E: removed member still admits';

    -- F. Read is admin-gated.
    perform pg_temp.become(v_admin);
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 2, 'F: admin should see both membership rows';
    perform pg_temp.become(v_other);
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 0, 'F: a stranger saw organisation members';

    raise notice '0099b organisation membership: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0099b_organisation_membership.test.sql
```
Expected: FAIL with `function public.invite_organisation_member(uuid, uuid, organisation_role) does not exist`.

- [ ] **Step 3: Write invite_organisation_member**

Create `supabase/schema/functions/invite_organisation_member.sql`:

```sql
-- public.invite_organisation_member
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- invite_organisation_member(organisation_id, account_id, role)  [2]
-- Admin-gated propose half. Writes an 'invited' membership; grants nothing.
-- Idempotent: re-inviting refreshes invited_at and the offered role, and never
-- demotes an already-active member back to 'invited'.
-- ---------------------------------------------------------------------------
create or replace function public.invite_organisation_member(
    p_organisation_id uuid,
    p_account_id      uuid,
    p_role            public.organisation_role default 'member'
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'invite_organisation_member: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;
    if not exists (select 1 from public.account a
                    where a.id = p_account_id and a.closed_at is null) then
        raise exception 'invite_organisation_member: account % does not exist', p_account_id;
    end if;

    insert into public.organisation_membership
        (organisation_id, account_id, role, state, invited_at)
    values
        (p_organisation_id, p_account_id, p_role, 'invited', now())
    on conflict (organisation_id, account_id) do update
        set role       = excluded.role,
            invited_at = excluded.invited_at,
            state      = case when public.organisation_membership.state = 'active'
                              then public.organisation_membership.state
                              else 'invited' end,
            removed_at = null;

    perform public._audit_append(
        null, 'organisation.member_invited', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', p_account_id, 'role', p_role)
    );
end;
$$;

comment on function public.invite_organisation_member(uuid, uuid, public.organisation_role) is
    'ADR-0055 — admin invites an account into the organisation (propose half; grants nothing until accepted).';

revoke execute on function public.invite_organisation_member(uuid, uuid, public.organisation_role) from public, anon;
grant execute on function public.invite_organisation_member(uuid, uuid, public.organisation_role)  to authenticated;
```

- [ ] **Step 4: Write accept_organisation_invitation**

Create `supabase/schema/functions/accept_organisation_invitation.sql`:

```sql
-- public.accept_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- accept_organisation_invitation(organisation_id)  [2]
-- Invitee-gated accept half. Only the invited account may accept, and only
-- against a live 'invited' row. Idempotent on an already-active membership.
-- ---------------------------------------------------------------------------
create or replace function public.accept_organisation_invitation(p_organisation_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account uuid := auth.uid();
    v_state   public.organisation_member_state;
begin
    if v_account is null then
        raise exception 'accept_organisation_invitation: no authenticated principal';
    end if;

    select m.state into v_state
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.account_id = v_account;

    if v_state is null then
        raise exception 'accept_organisation_invitation: no invitation for caller in %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    if v_state = 'active' then
        return;  -- idempotent
    end if;

    if v_state <> 'invited' then
        raise exception 'accept_organisation_invitation: membership is %, not invited', v_state;
    end if;

    update public.organisation_membership
       set state = 'active', accepted_at = now(), removed_at = null
     where organisation_id = p_organisation_id
       and account_id = v_account;

    perform public._audit_append(
        null, 'organisation.member_accepted', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', v_account)
    );
end;
$$;

comment on function public.accept_organisation_invitation(uuid) is
    'ADR-0055 — the invited account accepts (accept half). Only the invitee, only against a live invitation.';

revoke execute on function public.accept_organisation_invitation(uuid) from public, anon;
grant execute on function public.accept_organisation_invitation(uuid)  to authenticated;
```

- [ ] **Step 5: Write set_organisation_role, remove_organisation_member and list_organisation_members**

Create `supabase/schema/functions/set_organisation_role.sql`:

```sql
-- public.set_organisation_role
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_organisation_role(organisation_id, account_id, role)
-- Admin-gated. Refuses to remove the LAST active admin — an organisation with
-- no admin is unmanageable and has a live subscription attached to it.
-- ---------------------------------------------------------------------------
create or replace function public.set_organisation_role(
    p_organisation_id uuid,
    p_account_id      uuid,
    p_role            public.organisation_role
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_admins int;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'set_organisation_role: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    if p_role = 'member' then
        select count(*) into v_admins
          from public.organisation_membership m
         where m.organisation_id = p_organisation_id
           and m.role = 'admin' and m.state = 'active'
           and m.account_id <> p_account_id;
        if v_admins = 0 then
            raise exception 'set_organisation_role: refusing to demote the last active admin';
        end if;
    end if;

    update public.organisation_membership
       set role = p_role
     where organisation_id = p_organisation_id
       and account_id = p_account_id;

    perform public._audit_append(
        null, 'organisation.role_set', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', p_account_id, 'role', p_role)
    );
end;
$$;

comment on function public.set_organisation_role(uuid, uuid, public.organisation_role) is
    'ADR-0055 — admin grants or revokes organisation governance. Refuses to demote the last active admin.';

revoke execute on function public.set_organisation_role(uuid, uuid, public.organisation_role) from public, anon;
grant execute on function public.set_organisation_role(uuid, uuid, public.organisation_role)  to authenticated;
```

Create `supabase/schema/functions/remove_organisation_member.sql`:

```sql
-- public.remove_organisation_member
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- remove_organisation_member(organisation_id, account_id)
-- Admin-gated. Stamps 'removed'. Seat reclamation and sponsorship withdrawal
-- are separate acts (Tasks 3 and 6) so each stays independently testable.
-- Refuses to remove the last active admin. Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.remove_organisation_member(
    p_organisation_id uuid,
    p_account_id      uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_admins int;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'remove_organisation_member: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    select count(*) into v_admins
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.role = 'admin' and m.state = 'active'
       and m.account_id <> p_account_id;
    if v_admins = 0 then
        raise exception 'remove_organisation_member: refusing to remove the last active admin';
    end if;

    update public.organisation_membership
       set state = 'removed', removed_at = now()
     where organisation_id = p_organisation_id
       and account_id = p_account_id
       and state <> 'removed';

    perform public._audit_append(
        null, 'organisation.member_removed', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', p_account_id)
    );
end;
$$;

comment on function public.remove_organisation_member(uuid, uuid) is
    'ADR-0055 — admin removes a member (state -> removed). Seat and sponsorship reclamation are separate acts.';

revoke execute on function public.remove_organisation_member(uuid, uuid) from public, anon;
grant execute on function public.remove_organisation_member(uuid, uuid)  to authenticated;
```

Create `supabase/schema/functions/list_organisation_members.sql`:

```sql
-- public.list_organisation_members
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_members(organisation_id)
-- Admin-gated INSIDE the query: a non-admin gets an empty result rather than an
-- error, matching list_pending_capture_requests.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_members(p_organisation_id uuid)
returns table (
    account_id  uuid,
    role        public.organisation_role,
    state       public.organisation_member_state,
    invited_at  timestamptz,
    accepted_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id, m.role, m.state, m.invited_at, m.accepted_at
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by m.invited_at;
$$;

comment on function public.list_organisation_members(uuid) is
    'ADR-0055 — the admin roster read. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_members(uuid) from public, anon;
grant execute on function public.list_organisation_members(uuid)  to authenticated;
```

- [ ] **Step 6: Register the five function files in `supabase/config.toml`**

Four are `language plpgsql` and go in the plpgsql group in alphabetical position: `accept_organisation_invitation.sql`, `invite_organisation_member.sql`, `remove_organisation_member.sql`, `set_organisation_role.sql`. One is `language sql` and goes in the SQL group in alphabetical position: `list_organisation_members.sql` (after `list_my_premises.sql`).

- [ ] **Step 7: Run the test to verify it passes**

```
supabase db reset
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0099b_organisation_membership.test.sql
```
Expected: PASS, ending with `NOTICE: 0099b organisation membership: all assertions passed`.

- [ ] **Step 8: Commit**

```bash
git add supabase/config.toml supabase/schema/functions/invite_organisation_member.sql supabase/schema/functions/accept_organisation_invitation.sql supabase/schema/functions/set_organisation_role.sql supabase/schema/functions/remove_organisation_member.sql supabase/schema/functions/list_organisation_members.sql supabase/tests/0099b_organisation_membership.test.sql
git commit -m "feat(org): two-sided organisation membership invite, accept, role and removal"
```

---

### Task 3: Organisation-owned seats

**Files:**
- Create: `supabase/migrations/0100_organisation_owned_seats.sql`
- Modify: `supabase/schema/functions/is_licence_owner.sql`
- Create: `supabase/schema/functions/sync_organisation_subscription.sql`
- Create: `supabase/schema/functions/list_organisation_seats.sql`
- Test: `supabase/tests/0100_organisation_owned_seats.test.sql`

**Interfaces:**
- Consumes: `public.is_organisation_admin(uuid)` from Task 1; existing `public.subscription`, `public.licence`, `public.assign_licence(uuid, uuid)`, `public.accept_licence(uuid)`, `public.revoke_licence(uuid)`.
- Produces:
  - `public.licence_product` enum: `photographer | streaming`
  - `public.licence.product` column, `public.licence.organisation_id` column, `public.subscription.organisation_id` column
  - `public.is_licence_owner(p_licence_id uuid) returns boolean` — now also true for an admin of the owning organisation
  - `public.sync_organisation_subscription(p_organisation_id uuid, p_external_ref text, p_photographer_seats int, p_streaming_seats int, p_tier text, p_renews_at timestamptz) returns uuid`
  - `public.list_organisation_seats(p_organisation_id uuid) returns table(licence_id uuid, product public.licence_product, assignee_id uuid)`

The existing `owner_id` columns become nullable, with a check that exactly one owner is set. Every existing row keeps an account owner and is backfilled `product = 'photographer'`, because every seat that exists today is a capture seat.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0100_organisation_owned_seats.test.sql`:

```sql
-- 0100_organisation_owned_seats.test.sql
--
-- Contract under test:
--   A. sync_organisation_subscription mints the right seat counts per product.
--   B. It is idempotent on (provider, external_ref) — a replay does not duplicate.
--   C. An organisation ADMIN passes is_licence_owner for an org-owned seat;
--      a plain member and a stranger do not.
--   D. An admin can assign an org seat, and the assignee can accept it.
--   E. Reducing the seat count reclaims only UNASSIGNED seats.
--   F. A non-admin cannot sync the organisation's subscription.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_staff  uuid := gen_random_uuid();
    v_other  uuid := gen_random_uuid();
    v_org    uuid;
    v_sub    uuid;
    v_sub2   uuid;
    v_lic    uuid;
    v_n      int;
    v_raised boolean;
begin
    insert into auth.users (id, email) values
        (v_admin, 's-admin@test.local'),
        (v_staff, 's-staff@test.local'),
        (v_other, 's-other@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('s-admin@test.local');
    perform pg_temp.become(v_staff); perform public.create_account('s-staff@test.local');
    perform pg_temp.become(v_other); perform public.create_account('s-other@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    perform public.invite_organisation_member(v_org, v_staff, 'member');
    perform pg_temp.become(v_staff); perform public.accept_organisation_invitation(v_org);

    -- A. Mint seats.
    perform pg_temp.become(v_admin);
    v_sub := public.sync_organisation_subscription(v_org, 'web-greenfield-001', 3, 5, 'org', null);
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer';
    assert v_n = 3, 'A: expected 3 photographer seats, got ' || v_n;
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming';
    assert v_n = 5, 'A: expected 5 streaming seats, got ' || v_n;

    -- B. Idempotent replay.
    v_sub2 := public.sync_organisation_subscription(v_org, 'web-greenfield-001', 3, 5, 'org', null);
    assert v_sub2 = v_sub, 'B: replay minted a second subscription';
    select count(*) into v_n from public.licence l where l.organisation_id = v_org;
    assert v_n = 8, 'B: replay duplicated seats, total is ' || v_n;

    -- C. Ownership predicate.
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' limit 1;
    perform pg_temp.become(v_admin);
    assert public.is_licence_owner(v_lic), 'C: org admin does not own an org seat';
    perform pg_temp.become(v_staff);
    assert not public.is_licence_owner(v_lic), 'C: plain member owns an org seat';
    perform pg_temp.become(v_other);
    assert not public.is_licence_owner(v_lic), 'C: stranger owns an org seat';

    -- D. Assign and accept.
    perform pg_temp.become(v_admin);
    perform public.assign_licence(v_lic, v_staff);
    perform pg_temp.become(v_staff);
    perform public.accept_licence(v_lic);
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'D: seat not assigned to the staffer';

    -- E. Shrink: the assigned seat survives, an unassigned one is reclaimed.
    perform pg_temp.become(v_admin);
    perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 2, 5, 'org', null);
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer';
    assert v_n = 2, 'E: expected 2 photographer seats after shrink, got ' || v_n;
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'E: shrink reclaimed the ASSIGNED seat';

    -- F. Non-admin cannot sync.
    perform pg_temp.become(v_staff);
    v_raised := false;
    begin
        perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 9, 9, 'org', null);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: a plain member synced the organisation subscription';

    raise notice '0100 organisation owned seats: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0100_organisation_owned_seats.test.sql
```
Expected: FAIL with `column l.organisation_id does not exist`.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0100_organisation_owned_seats.sql`:

```sql
-- 0100_organisation_owned_seats.sql
--
-- ADR-0055 — a subscription and a seat may be owned by an ORGANISATION rather
-- than by one human account, so a school's licensing outlives whoever bought it.
--
-- owner_id becomes nullable and a check enforces EXACTLY ONE owner. Every
-- existing row keeps its account owner untouched.
--
-- licence gains a product axis. The existing `kind` carries free-vs-paid; the
-- new `product` carries WHAT the seat entitles you to (ADR-0042: the R99
-- photographer licence, or the R49 streaming licence). Existing seats are all
-- capture seats and backfill to 'photographer'.

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'licence_product'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.licence_product as enum ('photographer', 'streaming');
  end if;
end $$;

alter table public.subscription
    add column if not exists organisation_id uuid references public.organisation (id) on delete cascade;

alter table public.licence
    add column if not exists organisation_id uuid references public.organisation (id) on delete cascade,
    add column if not exists product public.licence_product not null default 'photographer';

-- Backfill is implicit in the DEFAULT above; state it for the reader.
update public.licence set product = 'photographer' where product is null;

alter table public.subscription alter column owner_id drop not null;
alter table public.licence      alter column owner_id drop not null;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'subscription_exactly_one_owner') then
    alter table public.subscription add constraint subscription_exactly_one_owner check (
        (owner_id is not null and organisation_id is null) or
        (owner_id is null and organisation_id is not null)
    );
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'licence_exactly_one_owner') then
    alter table public.licence add constraint licence_exactly_one_owner check (
        (owner_id is not null and organisation_id is null) or
        (owner_id is null and organisation_id is not null)
    );
  end if;
end $$;

create index if not exists subscription_organisation_idx on public.subscription (organisation_id);
create index if not exists licence_organisation_idx      on public.licence (organisation_id);
create index if not exists licence_product_idx           on public.licence (product);

comment on column public.licence.product is
    'ADR-0042 / ADR-0055 — what the seat entitles you to: photographer (R99, shoot and publish, 200 GB of Flow into the pool) or streaming (R49, receive only). Orthogonal to kind, which carries free-vs-paid.';
comment on column public.licence.organisation_id is
    'ADR-0055 — the owning organisation when the seat is institutional. Exactly one of owner_id / organisation_id is set.';
```

- [ ] **Step 4: Rebuild is_licence_owner from its true-latest definition**

Replace the body of `supabase/schema/functions/is_licence_owner.sql` (keep the file's existing ADR-0050 header comment block above it):

```sql
-- ---------------------------------------------------------------------------
-- is_licence_owner(licence_id) — may the caller assign / revoke / transfer it?
-- Two arms (ADR-0055):
--   personal seat — the caller IS the owner account
--   organisation seat — the caller is an ACTIVE ADMIN of the owning organisation
-- A plain organisation member is not an owner.
-- ---------------------------------------------------------------------------
create or replace function public.is_licence_owner(p_licence_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.licence l
        where l.id = p_licence_id
          and (
                l.owner_id = auth.uid()
             or (l.organisation_id is not null
                 and public.is_organisation_admin(l.organisation_id))
          )
    );
$$;

comment on function public.is_licence_owner(uuid) is
    'data-model.md §8.2 / ADR-0055 — true when the caller owns the seat: the owning account, or an active admin of the owning organisation.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.is_licence_owner(uuid)    from public, anon;
grant execute on function public.is_licence_owner(uuid)     to authenticated;
```

- [ ] **Step 5: Write sync_organisation_subscription and list_organisation_seats**

Create `supabase/schema/functions/sync_organisation_subscription.sql`:

```sql
-- public.sync_organisation_subscription
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- sync_organisation_subscription(org, external_ref, photographer_seats,
--                                streaming_seats, tier, renews_at) -> sub id
-- The organisation sibling of sync_subscription. Admin-gated, idempotent on
-- (provider, external_ref), provider is always 'web'. Reconciles seat counts
-- PER PRODUCT: mints missing seats, and reclaims only UNASSIGNED surplus — an
-- in-use seat is never pulled out from under its holder.
-- ---------------------------------------------------------------------------
create or replace function public.sync_organisation_subscription(
    p_organisation_id    uuid,
    p_external_ref       text,
    p_photographer_seats integer,
    p_streaming_seats    integer,
    p_tier               text default null,
    p_renews_at          timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sub_id  uuid;
    v_owner   uuid;
    v_product public.licence_product;
    v_want    integer;
    v_have    integer;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'sync_organisation_subscription: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;
    if p_external_ref is null or btrim(p_external_ref) = '' then
        raise exception 'sync_organisation_subscription: external_ref must be non-empty'
            using errcode = '23502';
    end if;
    if p_photographer_seats < 0 or p_streaming_seats < 0 then
        raise exception 'sync_organisation_subscription: seat counts must be >= 0';
    end if;

    insert into public.subscription
        (organisation_id, provider, external_ref, paid_seat_count, tier, renews_at)
    values
        (p_organisation_id, 'web', p_external_ref,
         p_photographer_seats + p_streaming_seats, p_tier, p_renews_at)
    on conflict (provider, external_ref) do update
        set paid_seat_count = excluded.paid_seat_count,
            tier            = excluded.tier,
            renews_at       = excluded.renews_at
    returning id into v_sub_id;

    -- Owner immutability: refuse a replay that belongs to somebody else.
    select s.organisation_id into v_owner
      from public.subscription s where s.id = v_sub_id;
    if v_owner is distinct from p_organisation_id then
        raise exception 'sync_organisation_subscription: subscription % is not owned by %', v_sub_id, p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    foreach v_product in array array['photographer', 'streaming']::public.licence_product[]
    loop
        v_want := case when v_product = 'photographer'
                       then p_photographer_seats else p_streaming_seats end;

        select count(*) into v_have
          from public.licence l
         where l.subscription_id = v_sub_id and l.product = v_product;

        if v_have < v_want then
            insert into public.licence (kind, owner_id, organisation_id, assignee_id, subscription_id, product)
            select 'paid', null, p_organisation_id, null, v_sub_id, v_product
              from generate_series(1, v_want - v_have);
        elsif v_have > v_want then
            delete from public.licence
             where id in (
                 select l.id from public.licence l
                  where l.subscription_id = v_sub_id
                    and l.product = v_product
                    and l.assignee_id is null
                  limit v_have - v_want
             );
        end if;
    end loop;

    perform public._audit_append(
        null, 'organisation.subscription_synced', 'organisation', p_organisation_id,
        jsonb_build_object('photographer_seats', p_photographer_seats,
                           'streaming_seats', p_streaming_seats)
    );

    return v_sub_id;
end;
$$;

comment on function public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz) is
    'ADR-0055 — organisation seat reconcile. Admin-gated, idempotent on (provider, external_ref); reclaims only unassigned surplus seats.';

revoke execute on function public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz) from public, anon;
grant execute on function public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz)  to authenticated;
```

Create `supabase/schema/functions/list_organisation_seats.sql`:

```sql
-- public.list_organisation_seats
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_seats(organisation_id)
-- Admin-gated inside the query: a non-admin gets an empty result.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_seats(p_organisation_id uuid)
returns table (
    licence_id  uuid,
    product     public.licence_product,
    assignee_id uuid
)
language sql
stable
security definer
set search_path = ''
as $$
    select l.id, l.product, l.assignee_id
      from public.licence l
     where l.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by l.product, l.created_at;
$$;

comment on function public.list_organisation_seats(uuid) is
    'ADR-0055 — the admin seat inventory. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_seats(uuid) from public, anon;
grant execute on function public.list_organisation_seats(uuid)  to authenticated;
```

- [ ] **Step 6: Register the two new function files in `supabase/config.toml`**

`sync_organisation_subscription.sql` is `language plpgsql` — add it to the plpgsql group in alphabetical position (after `sync_subscription.sql`). `list_organisation_seats.sql` is `language sql` — add it to the SQL group after `list_organisation_members.sql`. `is_licence_owner.sql` is already listed; Task 1 moved `is_organisation_admin.sql` above it, which is what makes this task's rewrite apply cleanly.

- [ ] **Step 7: Run the test to verify it passes**

```
supabase db reset
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0100_organisation_owned_seats.test.sql
```
Expected: PASS, ending with `NOTICE: 0100 organisation owned seats: all assertions passed`.

- [ ] **Step 8: Run the existing commercial regression tests**

```
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0096_stream_subscription_owner_immutable.test.sql
```
Expected: PASS. Relaxing `owner_id` to nullable must not have broken the personal subscription path.

- [ ] **Step 9: Commit**

```bash
git add supabase/config.toml supabase/migrations/0100_organisation_owned_seats.sql supabase/schema/functions/is_licence_owner.sql supabase/schema/functions/sync_organisation_subscription.sql supabase/schema/functions/list_organisation_seats.sql supabase/tests/0100_organisation_owned_seats.test.sql
git commit -m "feat(org): organisation-owned subscriptions and seats with a product axis"
```

---

### Task 4: The organisation Flow pool

**Files:**
- Create: `supabase/migrations/0101_organisation_flow_pool.sql`
- Create: `supabase/schema/functions/_flow_pool_for_publisher.sql`
- Modify: `supabase/schema/functions/_flow_debit.sql`
- Test: `supabase/tests/0101_organisation_flow_pool.test.sql`

**Interfaces:**
- Consumes: `public.licence` with `organisation_id` and `product` from Task 3; the existing `public.flow_usage_period` and `public._flow_debit(uuid, bigint)`.
- Produces:
  - `public.organisation_flow_period` table: `organisation_id, period_start, bytes_used, updated_at`
  - `public._flow_pool_for_publisher(p_account uuid) returns uuid` — the owning organisation, or NULL for a personal publisher
  - `public._flow_debit(p_account uuid, p_bytes bigint) returns void` — now routes to the organisation pool when one applies

The delivery gate `fetch_stream_blob_ciphertext` is **not** edited. `_flow_debit` is the stable seam its own comment promised, and routing happens inside it.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0101_organisation_flow_pool.test.sql`:

```sql
-- 0101_organisation_flow_pool.test.sql
--
-- Contract under test:
--   A. A publisher with NO organisation seat debits the personal period, as before.
--   B. A publisher holding an ACCEPTED organisation photographer seat debits the
--      ORGANISATION pool, and not the personal period.
--   C. Two organisation photographers share one pool (the whole point).
--   D. A streaming-only organisation seat does NOT redirect the pool — receiving
--      is not publishing.
--   E. _flow_debit is internal: authenticated has no EXECUTE.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin uuid := gen_random_uuid();
    v_p1    uuid := gen_random_uuid();
    v_p2    uuid := gen_random_uuid();
    v_solo  uuid := gen_random_uuid();
    v_org   uuid;
    v_lic   uuid;
    v_bytes bigint;
begin
    insert into auth.users (id, email) values
        (v_admin, 'f-admin@test.local'), (v_p1, 'f-p1@test.local'),
        (v_p2, 'f-p2@test.local'),       (v_solo, 'f-solo@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('f-admin@test.local');
    perform pg_temp.become(v_p1);    perform public.create_account('f-p1@test.local');
    perform pg_temp.become(v_p2);    perform public.create_account('f-p2@test.local');
    perform pg_temp.become(v_solo);  perform public.create_account('f-solo@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    perform public.invite_organisation_member(v_org, v_p1, 'member');
    perform public.invite_organisation_member(v_org, v_p2, 'member');
    perform pg_temp.become(v_p1); perform public.accept_organisation_invitation(v_org);
    perform pg_temp.become(v_p2); perform public.accept_organisation_invitation(v_org);

    perform pg_temp.become(v_admin);
    perform public.sync_organisation_subscription(v_org, 'web-flow-001', 2, 1, 'org', null);

    -- A. Solo publisher -> personal period.
    perform public._flow_debit(v_solo, 1000);
    select f.bytes_used into v_bytes from public.flow_usage_period f
      where f.account_id = v_solo and f.period_start = date_trunc('month', now())::date;
    assert v_bytes = 1000, 'A: solo publisher did not debit the personal period';

    -- Assign photographer seats to p1 and p2.
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_p1);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_p2);

    -- B. Organisation photographer -> organisation pool.
    perform public._flow_debit(v_p1, 5000);
    select p.bytes_used into v_bytes from public.organisation_flow_period p
      where p.organisation_id = v_org and p.period_start = date_trunc('month', now())::date;
    assert v_bytes = 5000, 'B: organisation photographer did not debit the org pool';
    assert not exists (select 1 from public.flow_usage_period f where f.account_id = v_p1),
        'B: organisation photographer also debited a personal period';

    -- C. Two photographers, one pool.
    perform public._flow_debit(v_p2, 2500);
    select p.bytes_used into v_bytes from public.organisation_flow_period p
      where p.organisation_id = v_org and p.period_start = date_trunc('month', now())::date;
    assert v_bytes = 7500, 'C: pool is not shared, got ' || v_bytes;

    -- D. A streaming seat does not redirect publishing.
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_solo);
    perform public._flow_debit(v_solo, 40);
    select f.bytes_used into v_bytes from public.flow_usage_period f
      where f.account_id = v_solo and f.period_start = date_trunc('month', now())::date;
    assert v_bytes = 1040, 'D: a streaming seat wrongly redirected the pool';

    -- E. Internal only.
    assert not has_function_privilege('authenticated', 'public._flow_debit(uuid, bigint)', 'EXECUTE'),
        'E: authenticated can call _flow_debit';

    raise notice '0101 organisation flow pool: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0101_organisation_flow_pool.test.sql
```
Expected: FAIL with `relation "public.organisation_flow_period" does not exist`.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0101_organisation_flow_pool.sql`:

```sql
-- 0101_organisation_flow_pool.sql
--
-- ADR-0055 — the organisation is the Flow pooling unit. ADR-0042 pools Flow
-- across a household of up to six via Apple Family Sharing; a school is not a
-- household and routinely has more than six staff, so the institutional pool
-- has to be ours.
--
-- Sibling of flow_usage_period (migration 0076), same shape, organisation-keyed.
-- Allowances and Expansion Pack balances are the pricing layer and are NOT in
-- this counter, exactly as 0076 states for the personal one.

create table if not exists public.organisation_flow_period (
    organisation_id uuid not null references public.organisation (id) on delete cascade,
    period_start    date not null,
    bytes_used      bigint not null default 0,
    updated_at      timestamptz not null default now(),
    primary key (organisation_id, period_start)
);

alter table public.organisation_flow_period enable row level security;
revoke all on public.organisation_flow_period from anon, authenticated;

comment on table public.organisation_flow_period is
    'ADR-0055 — organisation Flow usage rollup (bytes delivered per billing period), the institutional counterpart of flow_usage_period. One photographer can exhaust it for the whole organisation; that is the intended shared-pool behaviour.';
```

- [ ] **Step 4: Write the pool resolver**

Create `supabase/schema/functions/_flow_pool_for_publisher.sql`:

```sql
-- public._flow_pool_for_publisher
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _flow_pool_for_publisher(account) -> organisation id, or NULL
-- Which pool does this publisher's Flow come out of? An organisation-owned
-- PHOTOGRAPHER seat assigned to them means the organisation pays; anything else
-- (no seat, a personal seat, a streaming-only seat) means they do.
-- A streaming seat is a RECEIVE licence and never redirects publishing.
-- If somebody holds seats from more than one organisation, the oldest assigned
-- photographer seat wins — deterministic, and noted in ADR-0055 as an accepted
-- ambiguity rather than an engineered rule.
-- Internal: no client EXECUTE.
-- ---------------------------------------------------------------------------
create or replace function public._flow_pool_for_publisher(p_account uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select l.organisation_id
      from public.licence l
     where l.assignee_id = p_account
       and l.organisation_id is not null
       and l.product = 'photographer'
     order by l.created_at
     limit 1;
$$;

comment on function public._flow_pool_for_publisher(uuid) is
    'ADR-0055 — resolves the Flow pool a publisher draws from: their organisation when they hold an org photographer seat, otherwise NULL (personal).';

revoke all on function public._flow_pool_for_publisher(uuid) from public, anon, authenticated;
```

- [ ] **Step 5: Rebuild _flow_debit from its true-latest definition**

Replace the function body in `supabase/schema/functions/_flow_debit.sql` (keep the file's ADR-0050 header):

```sql
-- 4. _flow_debit(account, bytes): roll delivered bytes into the publisher's current-period usage.
--    STABLE INTERFACE (account, bytes) — unchanged, so the delivery hot path
--    (fetch_stream_blob_ciphertext) is NOT touched by organisation pooling.
--    ADR-0055: routes to the ORGANISATION pool when the publisher holds an
--    organisation photographer seat, otherwise to their personal period.
--    Internal: no client EXECUTE (revoked from PUBLIC); only the SECURITY DEFINER meter calls it.
create or replace function public._flow_debit(p_account uuid, p_bytes bigint)
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_org uuid;
begin
  if p_account is null or p_bytes is null or p_bytes <= 0 then
    return;
  end if;

  v_org := public._flow_pool_for_publisher(p_account);

  if v_org is not null then
    insert into public.organisation_flow_period (organisation_id, period_start, bytes_used, updated_at)
    values (v_org, date_trunc('month', now())::date, p_bytes, now())
    on conflict (organisation_id, period_start)
    do update set bytes_used = public.organisation_flow_period.bytes_used + excluded.bytes_used,
                  updated_at = now();
    return;
  end if;

  insert into public.flow_usage_period (account_id, period_start, bytes_used, updated_at)
  values (p_account, date_trunc('month', now())::date, p_bytes, now())
  on conflict (account_id, period_start)
  do update set bytes_used = public.flow_usage_period.bytes_used + excluded.bytes_used,
                updated_at = now();
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._flow_debit(uuid, bigint) from public, anon, authenticated;
```

- [ ] **Step 6: Register the new function file in `supabase/config.toml`**

`_flow_pool_for_publisher.sql` is `language sql` and is called by `_flow_debit.sql`, which is `language plpgsql` and therefore resolves at runtime — so no ordering exception is needed. Add it to the SQL group in alphabetical position, before `_stream_entitlement_admits.sql`. `_flow_debit.sql` is already listed.

- [ ] **Step 7: Run the test to verify it passes**

```
supabase db reset
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0101_organisation_flow_pool.test.sql
```
Expected: PASS, ending with `NOTICE: 0101 organisation flow pool: all assertions passed`.

- [ ] **Step 8: Commit**

```bash
git add supabase/config.toml supabase/migrations/0101_organisation_flow_pool.sql supabase/schema/functions/_flow_pool_for_publisher.sql supabase/schema/functions/_flow_debit.sql supabase/tests/0101_organisation_flow_pool.test.sql
git commit -m "feat(org): organisation flow pool routed through the existing _flow_debit seam"
```

---

### Task 5: Sponsored receive entitlement

**Files:**
- Create: `supabase/migrations/0102_organisation_sponsored_receive.sql`
- Create: `supabase/schema/functions/sponsor_stream_seat.sql`
- Create: `supabase/schema/functions/withdraw_stream_sponsorship.sql`
- Test: `supabase/tests/0102_organisation_sponsored_receive.test.sql`

**Interfaces:**
- Consumes: `public.is_organisation_admin(uuid)` from Task 1, org streaming seats from Task 3; the existing `public.stream_entitlement` and `public._stream_entitlement_admits(uuid)`.
- Produces:
  - `public.stream_entitlement.sponsoring_organisation_id` column
  - `public.sponsor_stream_seat(p_licence_id uuid, p_account_id uuid) returns void`
  - `public.withdraw_stream_sponsorship(p_licence_id uuid) returns void`

The existing `school_sponsored` value of `stream_entitlement_source` is reused; no new enum value. This is the one place where one account's action writes another account's entitlement, so the gate is written first and tested hardest.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0102_organisation_sponsored_receive.test.sql`:

```sql
-- 0102_organisation_sponsored_receive.test.sql
--
-- Contract under test:
--   A. An org admin holding an unassigned STREAMING seat can sponsor a parent:
--      the parent's entitlement becomes active/school_sponsored, and the seat
--      is assigned to them.
--   B. A NON-ADMIN cannot sponsor. This is the cross-account write, so it is
--      the assertion that matters most.
--   C. An admin cannot sponsor using a PHOTOGRAPHER seat.
--   D. Precedence: sponsorship does NOT overwrite an existing own_subscription.
--   E. Withdrawal lapses a sponsored parent and frees the seat.
--   F. Withdrawal does NOT lapse a parent who has their own subscription.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_par    uuid := gen_random_uuid();
    v_payer  uuid := gen_random_uuid();
    v_org    uuid;
    v_seat   uuid;
    v_seat2  uuid;
    v_photo  uuid;
    v_status public.stream_entitlement_status;
    v_source public.stream_entitlement_source;
    v_assg   uuid;
    v_raised boolean;
begin
    insert into auth.users (id, email) values
        (v_admin, 'sp-admin@test.local'), (v_par, 'sp-parent@test.local'),
        (v_payer, 'sp-payer@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('sp-admin@test.local');
    perform pg_temp.become(v_par);   perform public.create_account('sp-parent@test.local');
    perform pg_temp.become(v_payer); perform public.create_account('sp-payer@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    perform public.sync_organisation_subscription(v_org, 'web-sponsor-001', 1, 2, 'org', null);

    select l.id into v_seat from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;

    -- B first: a non-admin must not be able to do this.
    perform pg_temp.become(v_par);
    v_raised := false;
    begin
        perform public.sponsor_stream_seat(v_seat, v_par);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'B: a non-admin sponsored a seat';
    assert not exists (select 1 from public.stream_entitlement e
                        where e.account_id = v_par and e.status = 'active'),
        'B: a non-admin call still granted an entitlement';

    -- A. The admin sponsors.
    perform pg_temp.become(v_admin);
    perform public.sponsor_stream_seat(v_seat, v_par);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active', 'A: sponsored parent is not active';
    assert v_source = 'school_sponsored', 'A: source is not school_sponsored';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat;
    assert v_assg = v_par, 'A: seat not assigned to the parent';
    assert public._stream_entitlement_admits(v_par), 'A: gate does not admit the sponsored parent';

    -- C. A photographer seat cannot sponsor.
    select l.id into v_photo from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    v_raised := false;
    begin
        perform public.sponsor_stream_seat(v_photo, v_payer);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'C: a photographer seat was used to sponsor receive';

    -- D. Precedence: an own subscription is not overwritten.
    perform pg_temp.become(v_payer);
    perform public.sync_stream_subscription(
        'apple_iap'::public.subscription_provider, 'storekit-sp-payer', 'stream', null, null);
    perform pg_temp.become(v_admin);
    select l.id into v_seat2 from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;
    perform public.sponsor_stream_seat(v_seat2, v_payer);
    select e.source into v_source from public.stream_entitlement e where e.account_id = v_payer;
    assert v_source = 'own_subscription', 'D: sponsorship overwrote an own subscription';

    -- E. Withdrawal lapses the sponsored parent and frees the seat.
    perform public.withdraw_stream_sponsorship(v_seat);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'lapsed', 'E: withdrawal did not lapse the sponsored parent';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat;
    assert v_assg is null, 'E: seat not returned to the pool';

    -- F. Withdrawal leaves a self-paying account alone.
    perform public.withdraw_stream_sponsorship(v_seat2);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_payer;
    assert v_status = 'active' and v_source = 'own_subscription',
        'F: withdrawal lapsed an account that pays for itself';

    raise notice '0102 organisation sponsored receive: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0102_organisation_sponsored_receive.test.sql
```
Expected: FAIL with `function public.sponsor_stream_seat(uuid, uuid) does not exist`.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0102_organisation_sponsored_receive.sql`:

```sql
-- 0102_organisation_sponsored_receive.sql
--
-- ADR-0055 — an organisation may fund a parent's Streaming licence.
--
-- The stream_entitlement_source enum ALREADY carries 'school_sponsored' (added
-- in 0042) and the table already has sponsoring_click_id. Sponsorship is
-- organisation-level, not Click-level, so this adds the organisation column and
-- leaves sponsoring_click_id unused. No new enum value.

alter table public.stream_entitlement
    add column if not exists sponsoring_organisation_id uuid
        references public.organisation (id) on delete set null;

create index if not exists stream_entitlement_sponsoring_org_idx
    on public.stream_entitlement (sponsoring_organisation_id);

comment on column public.stream_entitlement.sponsoring_organisation_id is
    'ADR-0055 — the organisation funding this receive entitlement when source = school_sponsored. Account-scoped by decision: the licence covers the parent''s whole myClick, not only the sponsor''s photos.';
```

- [ ] **Step 4: Write sponsor_stream_seat**

Create `supabase/schema/functions/sponsor_stream_seat.sql`:

```sql
-- public.sponsor_stream_seat
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- sponsor_stream_seat(licence_id, account_id)
--
-- THE ONE CROSS-ACCOUNT WRITE IN SLICE 1 (ADR-0055 §2.4). Every other
-- entitlement path is self-scoped; this one lets an organisation admin light up
-- somebody else's receive entitlement. The gate is therefore narrow:
--   - the caller must be an ACTIVE ADMIN of the organisation owning the seat
--   - the seat must be an organisation-owned STREAMING seat
--   - the seat must be unassigned, or already assigned to this same account
-- and the ONLY row it may write is the entitlement of that seat's assignee.
--
-- PRECEDENCE: an own active subscription wins. A parent who already pays is not
-- downgraded, and the school is not billed for an existing customer — the seat
-- is still assigned so the admin's inventory is honest, but the entitlement row
-- is left alone.
-- ---------------------------------------------------------------------------
create or replace function public.sponsor_stream_seat(
    p_licence_id uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org      uuid;
    v_product  public.licence_product;
    v_assignee uuid;
    v_source   public.stream_entitlement_source;
    v_status   public.stream_entitlement_status;
begin
    select l.organisation_id, l.product, l.assignee_id
      into v_org, v_product, v_assignee
      from public.licence l where l.id = p_licence_id;

    if v_org is null then
        raise exception 'sponsor_stream_seat: % is not an organisation seat', p_licence_id
            using errcode = 'insufficient_privilege';
    end if;
    if not public.is_organisation_admin(v_org) then
        raise exception 'sponsor_stream_seat: caller is not an admin of %', v_org
            using errcode = 'insufficient_privilege';
    end if;
    if v_product <> 'streaming' then
        raise exception 'sponsor_stream_seat: seat % is a % seat, not a streaming seat', p_licence_id, v_product;
    end if;
    if v_assignee is not null and v_assignee <> p_account_id then
        raise exception 'sponsor_stream_seat: seat % is already assigned to another account', p_licence_id;
    end if;
    if not exists (select 1 from public.account a
                    where a.id = p_account_id and a.closed_at is null) then
        raise exception 'sponsor_stream_seat: account % does not exist', p_account_id;
    end if;

    update public.licence set assignee_id = p_account_id where id = p_licence_id;

    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = p_account_id;

    -- Precedence: never downgrade somebody who pays for themselves.
    if v_status = 'active' and v_source = 'own_subscription' then
        perform public._audit_append(
            null, 'organisation.sponsorship_skipped_self_paying', 'organisation', v_org,
            jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id)
        );
        return;
    end if;

    insert into public.stream_entitlement
        (account_id, status, source, sponsoring_organisation_id, updated_at)
    values
        (p_account_id, 'active', 'school_sponsored', v_org, now())
    on conflict (account_id) do update
        set status                     = 'active',
            source                     = 'school_sponsored',
            sponsoring_organisation_id = v_org,
            updated_at                 = now();

    perform public._audit_append(
        null, 'organisation.receive_sponsored', 'organisation', v_org,
        jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id)
    );
end;
$$;

comment on function public.sponsor_stream_seat(uuid, uuid) is
    'ADR-0055 — an organisation admin funds a parent''s receive entitlement from an unassigned organisation streaming seat. The only cross-account entitlement write in the system; an own active subscription always wins.';

revoke execute on function public.sponsor_stream_seat(uuid, uuid) from public, anon;
grant execute on function public.sponsor_stream_seat(uuid, uuid)  to authenticated;
```

- [ ] **Step 5: Write withdraw_stream_sponsorship**

Create `supabase/schema/functions/withdraw_stream_sponsorship.sql`:

```sql
-- public.withdraw_stream_sponsorship
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- withdraw_stream_sponsorship(licence_id)
-- Admin-gated. Frees the seat and drops the entitlement DOWN the precedence
-- list: an account with its own active subscription is untouched; an account
-- that was only sponsored lapses. Forward-only — photos already downloaded stay
-- with the parent, as everywhere else in the product. Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.withdraw_stream_sponsorship(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org      uuid;
    v_product  public.licence_product;
    v_assignee uuid;
begin
    select l.organisation_id, l.product, l.assignee_id
      into v_org, v_product, v_assignee
      from public.licence l where l.id = p_licence_id;

    if v_org is null then
        raise exception 'withdraw_stream_sponsorship: % is not an organisation seat', p_licence_id
            using errcode = 'insufficient_privilege';
    end if;
    if not public.is_organisation_admin(v_org) then
        raise exception 'withdraw_stream_sponsorship: caller is not an admin of %', v_org
            using errcode = 'insufficient_privilege';
    end if;

    update public.licence set assignee_id = null where id = p_licence_id;

    if v_assignee is null then
        return;  -- idempotent
    end if;

    update public.stream_entitlement e
       set status                     = 'lapsed',
           sponsoring_organisation_id = null,
           updated_at                 = now()
     where e.account_id = v_assignee
       and e.source = 'school_sponsored'
       and e.sponsoring_organisation_id = v_org;

    perform public._audit_append(
        null, 'organisation.sponsorship_withdrawn', 'organisation', v_org,
        jsonb_build_object('account_id', v_assignee, 'licence_id', p_licence_id)
    );
end;
$$;

comment on function public.withdraw_stream_sponsorship(uuid) is
    'ADR-0055 — ends a sponsorship: frees the seat and lapses the entitlement unless the account pays for itself. Forward-only.';

revoke execute on function public.withdraw_stream_sponsorship(uuid) from public, anon;
grant execute on function public.withdraw_stream_sponsorship(uuid)  to authenticated;
```

- [ ] **Step 6: Register the two new function files in `supabase/config.toml`**

Both `sponsor_stream_seat.sql` and `withdraw_stream_sponsorship.sql` are `language plpgsql` — add them to the plpgsql group in alphabetical position.

- [ ] **Step 7: Run the test to verify it passes**

```
supabase db reset
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0102_organisation_sponsored_receive.test.sql
```
Expected: PASS, ending with `NOTICE: 0102 organisation sponsored receive: all assertions passed`.

- [ ] **Step 8: Commit**

```bash
git add supabase/config.toml supabase/migrations/0102_organisation_sponsored_receive.sql supabase/schema/functions/sponsor_stream_seat.sql supabase/schema/functions/withdraw_stream_sponsorship.sql supabase/tests/0102_organisation_sponsored_receive.test.sql
git commit -m "feat(org): organisation-sponsored receive entitlement with own-subscription precedence"
```

---

### Task 6: Salesperson and the commission ledger

**Files:**
- Create: `supabase/migrations/0103_salesperson_and_commission.sql`
- Create: `supabase/schema/functions/set_salesperson.sql`
- Create: `supabase/schema/functions/assign_organisation_salesperson.sql`
- Create: `supabase/schema/functions/set_organisation_discount.sql`
- Create: `supabase/schema/functions/accrue_organisation_commission.sql`
- Test: `supabase/tests/0103_salesperson_and_commission.test.sql`

**Interfaces:**
- Consumes: `public.organisation` from Task 1.
- Produces:
  - `public.salesperson` table: `account_id, default_rate_percent, state, created_at`
  - `public.commission_accrual` table: `id, organisation_id, salesperson_account_id, period_start, period_end, net_revenue, rate_percent, amount, created_at`
  - `public.commission_payout` table: `id, salesperson_account_id, period_covered, amount, paid_at, reference, method`
  - `public.set_salesperson(p_account_id uuid, p_default_rate_percent numeric, p_active boolean) returns void` — **operator only, granted to nobody**
  - `public.assign_organisation_salesperson(p_organisation_id uuid, p_account_id uuid) returns void` — **operator only**
  - `public.set_organisation_discount(p_organisation_id uuid, p_discount_percent numeric) returns void` — **operator only**
  - `public.accrue_organisation_commission(p_organisation_id uuid, p_period_start date, p_period_end date, p_net_revenue numeric) returns uuid` — **operator only**

Operator-only functions are `SECURITY DEFINER` with **no** `grant execute` at all, so they are reachable only with the service role. That is the whole access-control mechanism for them, and the test asserts it.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0103_salesperson_and_commission.test.sql`:

```sql
-- 0103_salesperson_and_commission.test.sql
--
-- Contract under test:
--   A. The operator functions are granted to NOBODY (not authenticated, not anon).
--   B. accrue_organisation_commission records the rate and revenue at the time,
--      using the per-organisation override when set and the default otherwise.
--   C. The accrual is computed on revenue AFTER the organisation discount.
--   D. Reassigning the salesperson does not rewrite past accruals.
--   E. An organisation with no salesperson accrues nothing.

begin;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_sales1 uuid := gen_random_uuid();
    v_sales2 uuid := gen_random_uuid();
    v_org    uuid;
    v_acc    uuid;
    v_who    uuid;
    v_amount numeric;
    v_rate   numeric;
    v_n      int;
begin
    insert into auth.users (id, email) values
        (v_admin, 'c-admin@test.local'), (v_sales1, 'c-s1@test.local'), (v_sales2, 'c-s2@test.local');
    perform set_config('request.jwt.claim.sub', v_admin::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin::text)::text, true);
    perform public.create_account('c-admin@test.local');
    perform set_config('request.jwt.claim.sub', v_sales1::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_sales1::text)::text, true);
    perform public.create_account('c-s1@test.local');
    perform set_config('request.jwt.claim.sub', v_sales2::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_sales2::text)::text, true);
    perform public.create_account('c-s2@test.local');

    perform set_config('request.jwt.claim.sub', v_admin::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin::text)::text, true);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');

    -- A. Operator-only posture.
    assert not has_function_privilege('authenticated', 'public.set_salesperson(uuid, numeric, boolean)', 'EXECUTE'),
        'A: authenticated can call set_salesperson';
    assert not has_function_privilege('authenticated', 'public.set_organisation_discount(uuid, numeric)', 'EXECUTE'),
        'A: authenticated can call set_organisation_discount';
    assert not has_function_privilege('authenticated', 'public.accrue_organisation_commission(uuid, date, date, numeric)', 'EXECUTE'),
        'A: authenticated can call accrue_organisation_commission';
    assert not has_function_privilege('anon', 'public.assign_organisation_salesperson(uuid, uuid)', 'EXECUTE'),
        'A: anon can call assign_organisation_salesperson';

    -- E. No salesperson -> no accrual.
    v_acc := public.accrue_organisation_commission(v_org, date '2026-08-01', date '2026-08-31', 10000);
    assert v_acc is null, 'E: accrued commission with no salesperson assigned';

    -- B. Default rate.
    perform public.set_salesperson(v_sales1, 12.5, true);
    perform public.assign_organisation_salesperson(v_org, v_sales1);
    v_acc := public.accrue_organisation_commission(v_org, date '2026-08-01', date '2026-08-31', 10000);
    select a.amount, a.rate_percent into v_amount, v_rate
      from public.commission_accrual a where a.id = v_acc;
    assert v_rate = 12.5, 'B: wrong rate, got ' || v_rate;
    assert v_amount = 1250, 'B: wrong amount, got ' || v_amount;

    -- C. Discount applies before commission.
    perform public.set_organisation_discount(v_org, 10);
    v_acc := public.accrue_organisation_commission(v_org, date '2026-09-01', date '2026-09-30', 10000);
    select a.amount into v_amount from public.commission_accrual a where a.id = v_acc;
    assert v_amount = 1125, 'C: discount not applied before commission, got ' || v_amount;

    -- D. Reassignment is forward-only.
    perform public.set_salesperson(v_sales2, 20, true);
    perform public.assign_organisation_salesperson(v_org, v_sales2);
    select count(*) into v_n from public.commission_accrual a
      where a.organisation_id = v_org and a.salesperson_account_id = v_sales1;
    assert v_n = 2, 'D: reassignment rewrote past accruals, sales1 rows = ' || v_n;
    v_acc := public.accrue_organisation_commission(v_org, date '2026-10-01', date '2026-10-31', 10000);
    select a.salesperson_account_id into v_who from public.commission_accrual a where a.id = v_acc;
    assert v_who = v_sales2, 'D: new accrual did not go to the new salesperson';

    raise notice '0103 salesperson and commission: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0103_salesperson_and_commission.test.sql
```
Expected: FAIL with `relation "public.commission_accrual" does not exist`.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0103_salesperson_and_commission.sql`:

```sql
-- 0103_salesperson_and_commission.sql
--
-- ADR-0055 §2.5 — the salesperson is a MUTABLE ASSIGNMENT over an IMMUTABLE
-- LEDGER. organisation.salesperson_account_id is current state; commission
-- accruals are history, each recording the revenue and the rate at the time it
-- was computed, so a later rate change or reassignment can never rewrite them.

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'salesperson_state'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.salesperson_state as enum ('active', 'inactive');
  end if;
end $$;

create table if not exists public.salesperson (
    account_id           uuid primary key references public.account (id) on delete cascade,
    default_rate_percent numeric(5,2) not null default 0,
    state                public.salesperson_state not null default 'active',
    created_at           timestamptz not null default now(),
    constraint salesperson_rate_range check (default_rate_percent >= 0 and default_rate_percent <= 100)
);

create table if not exists public.commission_accrual (
    id                    uuid primary key default gen_random_uuid(),
    organisation_id       uuid not null references public.organisation (id) on delete cascade,
    salesperson_account_id uuid not null references public.account (id) on delete restrict,
    period_start          date not null,
    period_end            date not null,
    -- Net of processor fees and AFTER the organisation discount, per ADR-0055.
    net_revenue           numeric(12,2) not null,
    -- The rate AT THE TIME. Never re-read from the salesperson row.
    rate_percent          numeric(5,2) not null,
    amount                numeric(12,2) not null,
    created_at            timestamptz not null default now(),
    constraint commission_accrual_period unique (organisation_id, period_start, period_end)
);

create index if not exists commission_accrual_salesperson_idx
    on public.commission_accrual (salesperson_account_id, period_start);

create table if not exists public.commission_payout (
    id                     uuid primary key default gen_random_uuid(),
    salesperson_account_id uuid not null references public.account (id) on delete restrict,
    period_covered         daterange not null,
    amount                 numeric(12,2) not null,
    paid_at                timestamptz,
    reference              text,
    method                 text,
    created_at             timestamptz not null default now()
);

alter table public.salesperson        enable row level security;
alter table public.commission_accrual enable row level security;
alter table public.commission_payout  enable row level security;
revoke all on public.salesperson        from anon, authenticated;
revoke all on public.commission_accrual from anon, authenticated;
revoke all on public.commission_payout  from anon, authenticated;

comment on table public.commission_accrual is
    'ADR-0055 §2.5 — immutable commission history. Records the rate and the revenue at the time; reassigning or removing a salesperson affects future periods only.';
```

- [ ] **Step 4: Write the operator-only functions**

Create `supabase/schema/functions/set_salesperson.sql`:

```sql
-- public.set_salesperson
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_salesperson(account_id, default_rate_percent, active)
-- OPERATOR ONLY — granted to NOBODY. Reachable with the service role and no
-- other way. Never self-serve: being a salesperson is a commercial arrangement.
-- Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.set_salesperson(
    p_account_id           uuid,
    p_default_rate_percent numeric,
    p_active               boolean default true
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if p_default_rate_percent < 0 or p_default_rate_percent > 100 then
        raise exception 'set_salesperson: rate must be between 0 and 100';
    end if;

    insert into public.salesperson (account_id, default_rate_percent, state)
    values (p_account_id, p_default_rate_percent,
            case when p_active then 'active' else 'inactive' end::public.salesperson_state)
    on conflict (account_id) do update
        set default_rate_percent = excluded.default_rate_percent,
            state                = excluded.state;
end;
$$;

comment on function public.set_salesperson(uuid, numeric, boolean) is
    'ADR-0055 — operator flags an account as a salesperson and sets its default rate. Granted to nobody; service role only.';

revoke all on function public.set_salesperson(uuid, numeric, boolean) from public, anon, authenticated;
```

Create `supabase/schema/functions/assign_organisation_salesperson.sql`:

```sql
-- public.assign_organisation_salesperson
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- assign_organisation_salesperson(organisation_id, account_id)
-- OPERATOR ONLY — granted to NOBODY. Points FUTURE accruals at a salesperson.
-- Passing NULL clears the assignment, after which the organisation accrues to
-- nobody. Never touches existing commission_accrual rows.
-- ---------------------------------------------------------------------------
create or replace function public.assign_organisation_salesperson(
    p_organisation_id uuid,
    p_account_id      uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if p_account_id is not null
       and not exists (select 1 from public.salesperson s
                        where s.account_id = p_account_id and s.state = 'active') then
        raise exception 'assign_organisation_salesperson: % is not an active salesperson', p_account_id;
    end if;

    update public.organisation
       set salesperson_account_id = p_account_id
     where id = p_organisation_id;
end;
$$;

comment on function public.assign_organisation_salesperson(uuid, uuid) is
    'ADR-0055 — operator points future accruals at a salesperson (NULL clears). Forward-only; never rewrites history.';

revoke all on function public.assign_organisation_salesperson(uuid, uuid) from public, anon, authenticated;
```

Create `supabase/schema/functions/set_organisation_discount.sql`:

```sql
-- public.set_organisation_discount
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_organisation_discount(organisation_id, discount_percent)
-- OPERATOR ONLY — granted to NOBODY. There is no published volume curve
-- (ADR-0055 §3); a discount is a negotiated field. Commission is computed AFTER
-- it, so a discount reduces the salesperson's share too.
-- ---------------------------------------------------------------------------
create or replace function public.set_organisation_discount(
    p_organisation_id  uuid,
    p_discount_percent numeric
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if p_discount_percent < 0 or p_discount_percent > 100 then
        raise exception 'set_organisation_discount: discount must be between 0 and 100';
    end if;

    update public.organisation
       set discount_percent = p_discount_percent
     where id = p_organisation_id;
end;
$$;

comment on function public.set_organisation_discount(uuid, numeric) is
    'ADR-0055 — operator sets a negotiated discount. Granted to nobody; service role only.';

revoke all on function public.set_organisation_discount(uuid, numeric) from public, anon, authenticated;
```

Create `supabase/schema/functions/accrue_organisation_commission.sql`:

```sql
-- public.accrue_organisation_commission
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- accrue_organisation_commission(org, period_start, period_end, net_revenue)
--   -> accrual id, or NULL when nobody is assigned
-- OPERATOR ONLY — granted to NOBODY. Writes ONE immutable ledger row per
-- (organisation, period), stamping the rate and the discounted revenue at the
-- time. Idempotent: re-running the same period returns the existing row rather
-- than double-paying.
-- p_net_revenue is revenue net of processor fees, BEFORE the organisation
-- discount; the discount is applied here so the ledger records what the
-- organisation was actually billed.
-- ---------------------------------------------------------------------------
create or replace function public.accrue_organisation_commission(
    p_organisation_id uuid,
    p_period_start    date,
    p_period_end      date,
    p_net_revenue     numeric
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sales    uuid;
    v_discount numeric;
    v_rate     numeric;
    v_override numeric;
    v_billed   numeric;
    v_id       uuid;
begin
    select o.salesperson_account_id, o.discount_percent, o.commission_rate_override
      into v_sales, v_discount, v_override
      from public.organisation o where o.id = p_organisation_id;

    if v_sales is null then
        return null;   -- nobody assigned: accrues to nobody
    end if;

    select a.id into v_id
      from public.commission_accrual a
     where a.organisation_id = p_organisation_id
       and a.period_start = p_period_start
       and a.period_end = p_period_end;
    if v_id is not null then
        return v_id;   -- idempotent
    end if;

    v_rate := coalesce(v_override,
                       (select s.default_rate_percent from public.salesperson s
                         where s.account_id = v_sales));
    if v_rate is null then
        raise exception 'accrue_organisation_commission: no rate for salesperson %', v_sales;
    end if;

    v_billed := p_net_revenue * (1 - coalesce(v_discount, 0) / 100);

    insert into public.commission_accrual
        (organisation_id, salesperson_account_id, period_start, period_end,
         net_revenue, rate_percent, amount)
    values
        (p_organisation_id, v_sales, p_period_start, p_period_end,
         v_billed, v_rate, round(v_billed * v_rate / 100, 2))
    returning id into v_id;

    return v_id;
end;
$$;

comment on function public.accrue_organisation_commission(uuid, date, date, numeric) is
    'ADR-0055 §2.5 — writes one immutable commission accrual per organisation period, stamping the rate and discounted revenue at the time. Granted to nobody; service role only.';

revoke all on function public.accrue_organisation_commission(uuid, date, date, numeric) from public, anon, authenticated;
```

- [ ] **Step 5: Add the commission rate override column**

The organisation table from Task 1 does not yet carry the override. Append to `supabase/migrations/0103_salesperson_and_commission.sql`:

```sql
alter table public.organisation
    add column if not exists commission_rate_override numeric(5,2);

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'organisation_commission_override_range') then
    alter table public.organisation add constraint organisation_commission_override_range
        check (commission_rate_override is null
               or (commission_rate_override >= 0 and commission_rate_override <= 100));
  end if;
end $$;

comment on column public.organisation.commission_rate_override is
    'ADR-0055 §2.5 — per-organisation commission rate, overriding the salesperson default. NULL means use the default.';
```

- [ ] **Step 6: Register the four new function files in `supabase/config.toml`**

All four are `language plpgsql` — add `accrue_organisation_commission.sql`, `assign_organisation_salesperson.sql`, `set_organisation_discount.sql` and `set_salesperson.sql` to the plpgsql group in alphabetical position. They are granted to nobody, which is an `EXECUTE` posture inside each file and nothing to do with this list; the seed path applies them regardless.

- [ ] **Step 7: Run the test to verify it passes**

```
supabase db reset
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f supabase/tests/0103_salesperson_and_commission.test.sql
```
Expected: PASS, ending with `NOTICE: 0103 salesperson and commission: all assertions passed`.

- [ ] **Step 8: Commit**

```bash
git add supabase/config.toml supabase/migrations/0103_salesperson_and_commission.sql supabase/schema/functions/set_salesperson.sql supabase/schema/functions/assign_organisation_salesperson.sql supabase/schema/functions/set_organisation_discount.sql supabase/schema/functions/accrue_organisation_commission.sql supabase/tests/0103_salesperson_and_commission.test.sql
git commit -m "feat(org): salesperson flag, operator discount, and the immutable commission ledger"
```

---

### Task 7: Full-suite regression and advisor check

**Files:**
- Test: every file in `supabase/tests/`

**Interfaces:**
- Consumes: everything from Tasks 1 to 6.
- Produces: no new code. This task is the gate that says slice 1 did not break the product it was added to.

Relaxing `owner_id` on two tables and rewriting `is_licence_owner` and `_flow_debit` touch paths that existing features depend on. That is the whole reason this is its own task with its own reviewer gate.

- [ ] **Step 1: Reset and apply every migration cleanly**

```
supabase db reset
```
Expected: all migrations 0001 to 0103 apply with no error.

- [ ] **Step 2: Run every test in the suite**

```bash
for f in supabase/tests/*.test.sql; do
  echo "--- $f"
  psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -f "$f" >/dev/null || echo "FAILED: $f"
done
```
Expected: no line beginning with `FAILED:`.

- [ ] **Step 3: Assert every new function pins its search path and none is over-granted**

```bash
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -c "
select p.proname,
       p.proconfig,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated_can_execute
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and (p.proname like '%organisation%'
        or p.proname in ('sponsor_stream_seat','withdraw_stream_sponsorship',
                         'set_salesperson','_flow_pool_for_publisher','_flow_debit',
                         'is_licence_owner'))
 order by p.proname;"
```
Expected: every row's `proconfig` contains a `search_path` entry (never NULL), and `authenticated_can_execute` is **false** for `set_salesperson`, `set_organisation_discount`, `assign_organisation_salesperson`, `accrue_organisation_commission`, `_flow_debit` and `_flow_pool_for_publisher`. Any other row may be true.

The `0029_authenticated_security_definer_function_executable` advisor will keep firing on the new RPCs. That is the intended posture — deny-all tables plus `EXECUTE`-only `SECURITY DEFINER` functions — and is not a defect.

- [ ] **Step 4: Verify no function was changed by a migration, and every new file is registered**

```bash
grep -lE "create or replace function" supabase/migrations/0099_*.sql supabase/migrations/010[0-3]_*.sql
```
Expected: no output. ADR-0050 requires every function change to live in `supabase/schema/functions/`.

```bash
for f in $(git diff --name-only origin/staging...HEAD -- supabase/schema/functions/); do
  b=$(basename "$f")
  grep -q "$b" supabase/config.toml || echo "UNREGISTERED: $b"
done
```
Expected: no line beginning with `UNREGISTERED:`. An unregistered function file is invisible to `supabase db reset` and to the deploy.

- [ ] **Step 5: Commit**

```bash
git commit --allow-empty -m "test(org): full suite green after organisation slice 1"
```

---

### Task 8: Amend the documents this work supersedes

**Files:**
- Modify: `docs/organisation-portal-slice-1-design.md`
- Modify: `docs/adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md`
- Modify: `docs/data-model.md` (section 6)
- Modify: `docs/myClick_founding_brief.md` (sections 5 and 14)
- Modify: `docs/library/library.json`

**Interfaces:**
- Consumes: the shipped schema from Tasks 1 to 6.
- Produces: documentation matching the code.

These are documents, so they commit **direct to main** through a worktree cut from `main` — never on the feature branch, never through a pull request.

- [ ] **Step 1: Correct the design document and the ADR**

Apply the three corrections from the top of this plan. In `docs/organisation-portal-slice-1-design.md` §4.5, replace the claim that a new `org_sponsored` source value is added with the fact that `school_sponsored` already exists and only a `sponsoring_organisation_id` column is new. In §6, replace the claim that the delivery gate changes with the fact that `_flow_debit` is the seam and `fetch_stream_blob_ciphertext` is untouched. In §10, remove the delivery-gate risk and keep the sponsorship-write risk. Make the same two corrections in ADR-0055's status paragraph and §2.3.

- [ ] **Step 2: Add the organisation entities to the data model**

In `docs/data-model.md` §6, after the existing `Subscription` and `Licence` table, add a row for `Organisation`, `OrganisationMembership`, `OrganisationFlowPeriod`, `Salesperson` and `CommissionAccrual`, each with its purpose and key fields, and a sentence stating that these sit outside the encryption boundary and carry no key or ciphertext.

- [ ] **Step 3: Rewrite founding brief §5**

Replace the paragraph asserting that a school's install "is just one Apple ID with the app installed on the marketing iPad" and that it "doesn't need special infrastructure, special pricing, or special engineering". The replacement states that a school registers an organisation, buys photographer and streaming seats in bulk under one web payment relationship, assigns them to staff and optionally to parents, shares one Flow pool, and is served by a salesperson who earns a recurring share. Keep the workflow-replacement pitch and the Mode B argument, which are unaffected.

- [ ] **Step 4: Rebase the §14 revenue projection**

Recompute the projection off the ADR-0042 prices: R99 per photographer seat per month, R49 per streaming seat, Flow Expansion Packs at R0.50/GB, less any negotiated organisation discount, less the salesperson commission share. State the assumptions inline so the arithmetic can be re-checked.

- [ ] **Step 5: Add the plan to the Library and rebuild**

Add one entry to `docs/library/library.json` under "Specs & plans" for `docs/organisation-portal-slice-1-plan.md`, then run:

```bash
python3 scripts/build-library.py
```
Expected: `Built docs/library/index.html` with a document count one higher than before.

- [ ] **Step 6: Commit direct to main**

```bash
git add docs/
git commit -m "docs(org): correct slice 1 design and ADR-0055, add organisation entities to the data model, rewrite brief sections 5 and 14"
git push origin HEAD:main
```
