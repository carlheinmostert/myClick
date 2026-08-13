# Organisation Portal Slice 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the Organisation as a first-class commercial entity — its membership, its seats, its shared Flow pool, school-sponsored parent receive licences, and the salesperson commission ledger — as data model and RPC surface only, exercised by SQL tests.

**Architecture:** Everything lands in Postgres behind `SECURITY DEFINER` RPCs. Tables, columns, types, indexes, policies and backfills go in numbered migrations; every function is edited in place as a canonical file under `supabase/schema/functions/` per [ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md). The organisation sits entirely outside the encryption boundary — no group key, no ciphertext, no Click relationship. Seats reuse the existing `licence` entity rather than a parallel one. The Flow pool hangs off the existing `_flow_debit` seam, so the delivery hot path is not touched.

**Tech Stack:** Postgres 15 (Supabase), plpgsql, plain transactional psql test scripts with `assert` and a `pg_temp.become()` impersonation helper. No pgTAP in this repo.

## Global Constraints

- **Migration ordinals are allocated explicitly:** 0104, 0105, 0106, 0107, 0108, 0109 — unique and sequential, one per task that adds a migration (Task 1 → 0104, Task 2 → 0105, Task 3 → 0106, Task 4 → 0107, Task 5 → 0108, Task 6 → 0109). If tasks are fanned out to parallel agents, each agent uses only the ordinal named in its task — never "the next free one".
- **Why the range starts at 0104 and not 0099.** The highest ordinal on this branch is `0098_optin_consent_marker_guard.sql`, so 0099 looks free and is not. `origin/feat/a-b-automated-testing` already claims **0099, 0100 and 0101**, is based on `staging` and targets `staging` exactly as this branch does, and is unmerged — so both branches would land colliding ordinals in the same directory. `scripts/check-migration-ordinals.py` fails the build on a duplicate ordinal and allowlists only `{0065_revoke_capture.sql, 0065_stream_notification_delivery.sql}`; nothing here qualifies for that exception. 0102 and 0103 are left as headroom for that branch. Before writing the first migration, re-check with `git ls-tree -r --name-only origin/feat/a-b-automated-testing -- supabase/migrations/ | tail` and `python3 scripts/check-migration-ordinals.py`; if another branch has since taken 0104-0109, renumber this whole plan upward as a block rather than interleaving.
- **Functions are never changed by a migration.** Edit the canonical file in `supabase/schema/functions/` in place ([ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md)). Rebuild from the true-latest definition, never a stale one.
- **Two different mechanisms apply the canonical function set, and they read different sources.** CI (`.github/workflows/supabase-sql-tests.yml`, the "Apply canonical schema/functions (ADR-0050)" step) applies them via `python3 scripts/sql_functions.py apply-order`, which emits all `language plpgsql` files first (alphabetically) and then **topologically sorts** the `language sql` files by scanning each body for `public.<name>(` references. The Supabase CLI's `[db.seed] sql_paths` list in `supabase/config.toml` is a separate, hand-maintained list. A function file that is missing from `config.toml` is invisible to the CLI seed path; a file missing from the repo is invisible to both.
- **Keep `config.toml` byte-order-identical to `apply-order`.** It is today — all 147 entries, same set and same order. That identity is what makes the two paths equivalent, and it is the reason no hand-placed ordering exception is needed: `apply-order` derives the topological order itself, so `is_organisation_admin.sql` lands before `is_licence_owner.sql` (which calls it) with no manual intervention. Do **not** assume the groups are alphabetical — they are not, and already are not today (`is_admin` precedes `fetch_rotation_reseal_inputs`) precisely because the topological sort demands it. After adding any function file, add its line to `config.toml` and then run the sync check below; if it prints anything other than `IN SYNC`, move your lines to match `apply-order`'s output.
- **Every table is deny-all:** `enable row level security`, no policies, `revoke all ... from anon, authenticated`.
- **Every function** is `security definer`, `set search_path = ''`, fully schema-qualified, with `revoke execute ... from public, anon` and `grant execute ... to authenticated` — except operator-only and internal functions, which are granted to nobody.
- **Idempotent and state-stamped.** No exception-driven control flow. Re-calling an RPC with the same inputs is a safe no-op.
- **Every `psql` invocation carries `-v ON_ERROR_STOP=1`.** Without it `psql` exits **0** on a failed `plpgsql` `assert`: the assert aborts the transaction, but the trailing `rollback` succeeds and becomes the exit status. A test suite driven by exit codes is therefore green while asserting nothing. This is not optional anywhere in this plan.
- **No emojis** in code, comments, or commit messages.
- **Branch:** `feat/org-portal`, based on `staging`, merging back to `staging`. Migrations are additive and idempotent.
- **Spelling:** `organisation` in SQL identifiers, comments and docs, matching the existing `licence` / `recognise` forms.

### Verify commands

`supabase db reset` **cannot work in this repo** and must not appear in any step. It was measured, not inferred: it dies at the duplicate `0065` ordinal (#757) with `duplicate key value violates unique constraint "schema_migrations_pkey"`, and even past that it re-seeds cluster globals and revokes the `supabase_auth_admin` membership that migration 0072 needs (measured: `pg_auth_members` 1 → 0), leaving a half-applied schema under a green exit. Use the two blocks below.

**Cold rebuild — run once at the start of the slice, and any time you want a virgin database.**

> **WARNING:** step 0 destroys the local stack's volume for whatever `project_id` `config.toml` names — in this repo that is `myclick`, i.e. Carl's actual local Supabase. Any data in it is gone. Warn before running it. It is unavoidable: a warm volume makes `supabase start` restore from backup, skip migrations and exit 0, which is worse than failing.

```bash
set -euo pipefail

export PATH="/opt/homebrew/opt/libpq/bin:$PATH"        # brew libpq is keg-only; psql lives here
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"
SUPER_URL="postgresql://supabase_admin:postgres@127.0.0.1:54322/postgres"
PARK=/tmp/mc-migrations-parked

# 0. Guarantee a cold volume.
supabase stop --no-backup

# 1. Park the migration chain and disable [db.seed], then bring the stack up EMPTY.
rm -rf "$PARK"; mkdir -p "$PARK"
mv supabase/migrations/*.sql "$PARK"/
cp supabase/config.toml /tmp/mc-config.toml.orig
trap 'mv -f /tmp/mc-config.toml.orig supabase/config.toml 2>/dev/null || true; mv -f "$PARK"/*.sql supabase/migrations/ 2>/dev/null || true' EXIT
python3 - <<'PY'
import re, pathlib
p = pathlib.Path("supabase/config.toml"); t = p.read_text()
t = re.sub(r"(?ms)^(\[db\.seed\]\n)(.*?)^enabled = true$", r"\1\2enabled = false", t, count=1)
p.write_text(t)
PY
supabase start -x studio,imgproxy,edge-runtime,logflare,vector,mailpit,realtime,postgres-meta
mv -f /tmp/mc-config.toml.orig supabase/config.toml

# 2. Refuse to build on anything but an empty database.
leftover="$(psql "$DB_URL" -v ON_ERROR_STOP=1 -t -A -c "select count(*) from pg_tables where schemaname='public';")"
if [ "$leftover" != "0" ]; then
  echo "Expected an empty public schema, found $leftover tables. Refusing to continue."; exit 1
fi

# 3. The three bootstrap deviations the committed chain cannot replay without (#826).
psql "$SUPER_URL" -v ON_ERROR_STOP=1 -c 'grant supabase_auth_admin to postgres;'
psql "$DB_URL"   -v ON_ERROR_STOP=1 -c 'create schema if not exists private;'
psql "$DB_URL"   -v ON_ERROR_STOP=1 -c 'create or replace function private.dispatch_stream_notifications_from_cron() returns bigint language sql as $stub$ select 0::bigint $stub$;'

# 4. Apply the chain in filename order. Do NOT rename the two 0065 files.
count=0
for m in $(ls -1 "$PARK"/*.sql | sort); do
  if ! psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$m" > /tmp/mc-migration.log 2>&1; then
    echo "MIGRATION FAILED: $(basename "$m")"; cat /tmp/mc-migration.log; exit 1
  fi
  count=$((count + 1))
done
mv -f "$PARK"/*.sql supabase/migrations/
trap - EXIT
echo "Applied $count migrations from zero."

# 5. Re-apply the ADR-0050 canonical function set, exactly as deploy and CI do.
files=()
while IFS= read -r line; do files+=("$line"); done < <(python3 scripts/sql_functions.py apply-order)
if [ "${#files[@]}" -eq 0 ]; then echo "apply-order returned nothing. Refusing to continue."; exit 1; fi
count=0
for f in "${files[@]}"; do
  if ! psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" > /tmp/mc-canonical.log 2>&1; then
    echo "CANONICAL APPLY FAILED: $f"; cat /tmp/mc-canonical.log; exit 1
  fi
  count=$((count + 1))
done
echo "Applied $count canonical function files (ADR-0050 apply-order)."
```

**Config sync check — run after every `config.toml` edit.** Self-verifying; it cannot rot the way a hand-written ordering rationale can.

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```

**Fast inner loop — the per-task verify.** Every test file opens a transaction and ends in `rollback`, and every migration in this plan is idempotent, so one cold rebuild serves the whole slice and each task re-applies only what it changed. Each task below spells out its own copy with its own filenames.

A passing test prints its own `NOTICE` lines and ends with `ROLLBACK`. A failing `assert` aborts with `ERROR: assertion failed`, and with `-v ON_ERROR_STOP=1` that becomes a non-zero exit.

## Corrections to the design document

Five things the design document got wrong or has since been overruled on. The plan below is built on the corrected picture; the design document has been amended to match, and ADR-0055 still needs the same amendments.

1. **The sponsored-receive enum value already exists.** `stream_entitlement_source` already contains `school_sponsored`, and the table already carries a `sponsoring_click_id`. No new enum value is needed — only a new `sponsoring_organisation_id` column. The existing `sponsoring_click_id` stays unused.
2. **The delivery gate does not change.** Migration 0076 already added the Flow meter, and it debits through `_flow_debit(account, bytes)` — a deliberately stable seam whose own comment says the pricing implementation can back it "without touching the hot path". The organisation pool is therefore implemented *inside* `_flow_debit`, and `fetch_stream_blob_ciphertext` is not edited at all. This removes the riskiest item named in the design.
3. **`flow_usage_period` already exists** as a per-account, per-month byte rollup. The organisation pool is a sibling table, not a replacement.
4. **The seat lifecycle DOES change.** Design §4.3 said `assign_licence`, `accept_licence`, `revoke_licence` and `transfer_licence` "need no behavioural change", and named `revoke_licence` as the seat-return path. Both are false once a seat can fund a receive entitlement: none of those four functions touches `stream_entitlement`, there is no trigger on `public.licence`, and `_stream_entitlement_admits` gates on `status` alone. So revoking a sponsored seat and re-sponsoring from it lets **one billed seat back an unlimited number of live entitlements**, and transferring it leaves the *old* assignee still entitled. Task 5 closes this by routing every unassign path through one shared helper.
5. **Organisation invitations are token invitations, not account-id invitations.** Founder decision, 2026-07-27, recorded below.

## Invitations in slice 1: what ships and what does not

**Slice 1 ships token invitations. Slice 2 adds only the email delivery.** An organisation invitee does **not** need an existing myClick account. The flow is the same one a Click invite already uses: the invitee receives a link, installs the app or opens the portal, registers if they have not already, and then presents the token. Binding happens at accept time from `auth.uid()` — the invitation row never names the invitee, carries no email address, and has no `accepted_by` column.

This replaces the earlier invite-by-account-id design, which could not express the case that matters most — a school inviting four hundred parents, most of whom have never installed myClick. There is nothing to point an account id at.

The machinery is mirrored from the Click invite rather than invented a second time: `public.invite` (migration `0016_clicks_read_and_durable_invite.sql`) plus the `create_invite` / `peek_invite` / `join_click` / `revoke_invite` family. Task 2 carries over the row id being the token, deny-all RLS with zero policies, the identical liveness predicate duplicated between a silent peek and a loud accept, `xmax = 0` redemption counting, idempotent revoke, and `authenticated`-only grants with `anon` revoked everywhere. It deliberately does **not** carry over the Click-specific crypto scaffolding — no `inviter_name_ciphertext`, no `inviter_identity_pubkey`, no `set_pending_name`, no `'Click <id-stub>'` name placeholder, no group-key rotation mass-revoke — because an organisation has no group key and its name is plaintext by design. Task 2 says which of those it drops and why, so nobody reinstates a privacy workaround as if it were house style.

What is genuinely slice 2 is the **delivery**: there is no email provider in the backend at all. Slice 1 mints the token and returns it; something has to carry the link to a human, and today that is a person copying it out of the portal.

---

### Task 1: Organisation and membership tables

**Files:**
- Create: `supabase/migrations/0104_organisation_foundation.sql`
- Create: `supabase/schema/functions/is_organisation_admin.sql`
- Create: `supabase/schema/functions/create_organisation.sql`
- Test: `supabase/tests/0104_organisation_foundation.test.sql`

**Interfaces:**
- Consumes: `public.account(id)` and `public.create_account(text)` from the existing schema.
- Produces:
  - `public.organisation` table with columns `id, name, billing_email, discount_percent, salesperson_account_id, state, created_at, created_by`
  - `public.organisation_membership` table with columns `organisation_id, account_id, role, state, joined_at, removed_at`
  - `public.organisation_state` enum: `active | suspended | closed`
  - `public.organisation_role` enum: `admin | member`
  - `public.organisation_member_state` enum: `active | removed`
  - `public.is_organisation_admin(p_organisation_id uuid) returns boolean`
  - `public.create_organisation(p_name text, p_billing_email text) returns uuid`

**There is no `invited` membership state, and that is a consequence of token invitations, not an oversight.** An invitation is a bearer capability that names nobody, so there is no account to write an `invited` row for — the membership row is minted at accept time, from `auth.uid()`. The portal's "who have we invited and not heard back from" view reads outstanding rows from `public.organisation_invitation` (Task 2), not from membership. The column is `joined_at` rather than `invited_at`/`accepted_at` for the same reason: for a token join those three instants are the same instant, and carrying all three would be inheriting a shape the data cannot fill.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0104_organisation_foundation.test.sql`:

```sql
-- 0104_organisation_foundation.test.sql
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

    raise notice '0104 organisation foundation: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

Run the cold rebuild from Global Constraints once (this is the start of the slice), then:

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0104_organisation_foundation.test.sql
```
Expected: FAIL with `type "public.organisation_role" does not exist`, and a **non-zero exit**.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0104_organisation_foundation.sql`:

```sql
-- 0104_organisation_foundation.sql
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
    -- No 'invited' value. An organisation invitation is a bearer token that names
    -- nobody (migration 0105), so no membership row exists until the invitee
    -- presents it; there is never an account to hold an 'invited' state. The
    -- outstanding-invitation view reads public.organisation_invitation instead.
    create type public.organisation_member_state as enum ('active', 'removed');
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
    state           public.organisation_member_state not null default 'active',
    -- The moment the account joined: for a token accept, minting and joining are
    -- the same instant, so there is one stamp and not an invited/accepted pair.
    joined_at       timestamptz not null default now(),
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
-- Gates every organisation-scoped write. A 'removed' membership never admits,
-- whatever its role, and a non-member has no row at all.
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
        (organisation_id, account_id, role, state, joined_at)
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

Add both lines to the `[db.seed] sql_paths` list:

```toml
  "./schema/functions/create_organisation.sql",
```
```toml
  "./schema/functions/is_organisation_admin.sql",
```

`create_organisation.sql` is `language plpgsql` and belongs in the first group; `is_organisation_admin.sql` is `language sql` and belongs in the second. Do not hand-reason about where inside each group — place them, then let the sync check decide:

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`. If it prints a diff, move your two lines to the positions `apply-order` chose and re-run. `apply-order` topologically sorts the `language sql` files, so it places `is_organisation_admin.sql` ahead of `is_licence_owner.sql` (which will call it from Task 3) on its own — there is no ordering exception to hand-place and no comment to write.

- [ ] **Step 7: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f supabase/migrations/0104_organisation_foundation.sql
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0104_organisation_foundation.test.sql
```
Expected: PASS, ending with `NOTICE: 0104 organisation foundation: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 8: Commit**

```bash
git add supabase/config.toml supabase/migrations/0104_organisation_foundation.sql supabase/schema/functions/is_organisation_admin.sql supabase/schema/functions/create_organisation.sql supabase/tests/0104_organisation_foundation.test.sql
git commit -m "feat(org): organisation and membership tables, admin predicate, create_organisation"
```

---

### Task 2: Organisation invitations and membership RPCs

> **Amendment (2026-08-13, A22 folded into A23/A24):** Organisation **cohort (unaddressed) join links are retired**. The historical steps below still describe how slice 1 minted bearer invitations (including reusable `max_uses = null` cohort links). That path is no longer product truth: `create_organisation_invitation` and `list_organisation_invitations` raise fail-loud; migration `0123` revoked live unaddressed invitations; invite by address via `invite_organisation_members_by_email`. Addressed-invitation accept/peek remain. Do not re-implement cohort minting from this plan. Normative record: [ADR-0058 §2.2](adr/0058-addressed-invitations-and-per-photographer-flow.md#22-organisation-cohort-join-links-are-retired).

**Files:**
- Create: `supabase/migrations/0105_organisation_invitation.sql`
- Create: `supabase/schema/functions/create_organisation_invitation.sql`
- Create: `supabase/schema/functions/peek_organisation_invitation.sql`
- Create: `supabase/schema/functions/accept_organisation_invitation.sql`
- Create: `supabase/schema/functions/revoke_organisation_invitation.sql`
- Create: `supabase/schema/functions/list_organisation_invitations.sql`
- Create: `supabase/schema/functions/set_organisation_role.sql`
- Create: `supabase/schema/functions/remove_organisation_member.sql`
- Create: `supabase/schema/functions/list_organisation_members.sql`
- Test: `supabase/tests/0105_organisation_invitation.test.sql`

**Interfaces:**
- Consumes: `public.is_organisation_admin(uuid)`, `public.organisation`, `public.organisation_membership` from Task 1.
- Produces:
  - `public.organisation_invitation` table with columns `id, organisation_id, created_by, role, expiry, max_uses, used_count, revoked_at, created_at`
  - `public.create_organisation_invitation(p_organisation_id uuid, p_role public.organisation_role, p_expiry timestamptz, p_max_uses integer) returns text`
  - `public.peek_organisation_invitation(p_invitation_token text) returns table(organisation_id uuid, organisation_name text, offered_role public.organisation_role, member_count integer)`
  - `public.accept_organisation_invitation(p_invitation_token text) returns uuid`
  - `public.revoke_organisation_invitation(p_invitation_token text) returns void`
  - `public.list_organisation_invitations(p_organisation_id uuid) returns table(invitation_id uuid, offered_role public.organisation_role, expiry timestamptz, max_uses integer, used_count integer, revoked_at timestamptz, created_at timestamptz, created_by uuid)`
  - `public.set_organisation_role(p_organisation_id uuid, p_account_id uuid, p_role public.organisation_role) returns void`
  - `public.remove_organisation_member(p_organisation_id uuid, p_account_id uuid) returns void`
  - `public.list_organisation_members(p_organisation_id uuid) returns table(account_id uuid, role public.organisation_role, state public.organisation_member_state, joined_at timestamptz, removed_at timestamptz)`

**The row id IS the token.** There is no separate token column, no invitee column, no email column. Everything about the shape is lifted from `public.invite` in `0016_clicks_read_and_durable_invite.sql`.

**Still two-sided.** The admin's act is minting an invitation scoped to one organisation and one offered role; the invitee's act is presenting the token. Nobody is dropped into a role without doing something themselves, which is the whole point of the propose-and-accept discipline. What changes is only that the propose half no longer has to name a person who may not exist yet.

**What is carried over from the Click invite, deliberately:** id-as-token; deny-all RLS with zero policies; no invitee binding at mint; the identical liveness predicate duplicated between a silent peek and a loud accept; `xmax = 0` redemption counting; idempotent revoke; `authenticated`-only grants with `anon` revoked everywhere; and empty-result-not-exception for the preview.

**What is deliberately NOT carried over, and why:**
1. `inviter_name_ciphertext` and `inviter_identity_pubkey` — AES-GCM sealed under the *Click group key* and an ECIES wrap target respectively. An organisation has no group key. The column is already dead even for Clicks (the invite link never carries the group key, so no previewer can decrypt it).
2. `set_pending_name` — pure key-distribution machinery, so the admitting admin can read a joiner's name before the group key is shared. No analogue.
3. The `'Click <id-stub>'` name placeholder — that exists only because `click.name` became ciphertext (0023) and a non-member holds no group key (0024). An organisation name is plaintext and, for an invite preview, is the entire point. `peek_organisation_invitation` returns the **real** name. Shipping a portal that previews "Org 7QF2" would be copying a privacy workaround as if it were house style.
4. The `&c=` / `&i=` link parameters in `InviteLinks.swift` — compensation for `peek_invite` being unable to name anything. Unnecessary once the peek returns a real name.
5. `rotate_group_key`'s blanket invite revocation — fires because the invite ciphertext is bound to the old key version. No key, no rotation, nothing to mass-revoke.
6. A `pending` membership state — in a Click that is crypto sequencing (admission is when the group key is distributed, PROTOCOL.md §6.2), not a governance preference. An organisation has no key to distribute, so accepting a token makes you `active` immediately.

**Two rough edges in the Click flow that are fixed rather than inherited:**
- `max_uses` is enforced by both `peek_invite` and `join_click` but is **never written** by `create_invite`, so it is dead code. Here it is written: `p_max_uses` defaults to **1**, so a link handed to one person is single-use; passing `null` makes it a reusable link, which is what a school wants for a parent cohort.
- `create_invite` is `is_member`-gated while `revoke_invite` is `is_admin`-gated, so an ordinary member can mint an invite they cannot kill. Both organisation functions are `is_organisation_admin`-gated. Admission to a commercial entity is not a peer act.

**One client-side consequence to hold onto, though it is not slice 1's code.** Every RPC here is `authenticated`-only, including the peek — `anon` gets nothing. So an invitee must sign in or register *before* the token can be presented at all, which means the token has to survive the sign-in detour. iOS already solves this with `ios/myClick/Clicks/PendingInviteStore.swift` (Keychain-backed, TTL'd, cleared on sign-out and on successful join). The web portal needs the same durability in its own storage. Not built here; recorded so it is not discovered late.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0105_organisation_invitation.test.sql`:

```sql
-- 0105_organisation_invitation.test.sql
--
-- Contract under test:
--   A. An admin mints an invitation. No membership row is created, and the
--      returned token IS the row id.
--   B. peek returns the REAL organisation name and the offered role, to a caller
--      who is not a member of anything.
--   C. An account that DID NOT EXIST when the invitation was minted can register
--      and then accept. That is the whole point of the founder decision.
--   D. Re-accepting is a safe no-op and does not double-count the redemption.
--   E. A single-use invitation is spent: peek goes empty, a second account raises.
--   F. Revoked, expired and malformed tokens: peek returns ZERO ROWS and never
--      raises; accept raises loudly.
--   G. A non-admin can neither mint nor revoke.
--   H. Accepting does not silently change an existing member's role.
--   I. Removal stamps 'removed' and strips the admin predicate. A removed account
--      presenting a PRE-removal token stays removed; a FRESH invitation reinstates.
--   J. Both admin reads are gated: a stranger gets zero rows, not an error.
--   K. The last active admin cannot be demoted or removed.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_staff   uuid := gen_random_uuid();
    v_late    uuid := gen_random_uuid();
    v_other   uuid := gen_random_uuid();
    v_org     uuid;
    v_token   text;
    v_token2  text;
    v_token3  text;
    v_dead    text;
    v_back    uuid;
    v_state   public.organisation_member_state;
    v_role    public.organisation_role;
    v_name    text;
    v_joined  timestamptz;
    v_used    integer;
    v_n       int;
    v_raised  boolean;
begin
    insert into auth.users (id, email) values
        (v_admin, 'i-admin@test.local'),
        (v_staff, 'i-staff@test.local'),
        (v_other, 'i-other@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('i-admin@test.local');
    perform pg_temp.become(v_staff); perform public.create_account('i-staff@test.local');
    perform pg_temp.become(v_other); perform public.create_account('i-other@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');

    -- A. Mint. No membership row appears; the token is the row id.
    v_token := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    assert v_token is not null, 'A: create_organisation_invitation returned null';
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org;
    assert v_n = 1, 'A: minting an invitation created a membership row (should be creator only)';
    select count(*) into v_n from public.organisation_invitation i
      where i.id = v_token::uuid and i.organisation_id = v_org and i.role = 'member';
    assert v_n = 1, 'A: the returned token is not the invitation row id';

    -- B. Peek, as a total stranger. The REAL name, not a placeholder.
    perform pg_temp.become(v_other);
    select p.organisation_name, p.offered_role, p.member_count
      into v_name, v_role, v_n
      from public.peek_organisation_invitation(v_token) p;
    assert v_name = 'Greenfield School', 'B: peek did not return the real organisation name';
    assert v_role = 'member', 'B: peek did not return the offered role';
    assert v_n = 1, 'B: peek member_count wrong, got ' || v_n;

    -- C. An account that did not exist at mint time registers, then accepts.
    --    auth.users row + create_account happen AFTER the invitation was minted.
    insert into auth.users (id, email) values (v_late, 'i-late@test.local');
    perform pg_temp.become(v_late); perform public.create_account('i-late@test.local');
    v_back := public.accept_organisation_invitation(v_token);
    assert v_back = v_org, 'C: accept did not return the organisation id';
    select m.state, m.role, m.joined_at into v_state, v_role, v_joined
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'active', 'C: accept did not activate the membership';
    assert v_role  = 'member', 'C: accept did not take the offered role';
    assert v_joined is not null, 'C: joined_at not stamped';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token::uuid;
    assert v_used = 1, 'C: redemption not counted, used_count = ' || v_used;

    -- D. Re-accepting is idempotent and does not double-count.
    v_back := public.accept_organisation_invitation(v_token);
    assert v_back = v_org, 'D: idempotent re-accept did not return the organisation id';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token::uuid;
    assert v_used = 1, 'D: re-accept double-counted the redemption, used_count = ' || v_used;

    -- E. Single-use invitation is spent: peek empty, a second account raises.
    perform pg_temp.become(v_other);
    select count(*) into v_n from public.peek_organisation_invitation(v_token);
    assert v_n = 0, 'E: peek still returns a spent single-use invitation';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_token);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'E: a second account redeemed a single-use invitation';

    -- F. Revoked / expired / malformed. Peek stays silent; accept is loud.
    perform pg_temp.become(v_admin);
    v_dead := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', null);
    perform public.revoke_organisation_invitation(v_dead);
    perform public.revoke_organisation_invitation(v_dead);   -- idempotent, must not raise
    perform pg_temp.become(v_other);
    select count(*) into v_n from public.peek_organisation_invitation(v_dead);
    assert v_n = 0, 'F: peek returned a revoked invitation';
    select count(*) into v_n from public.peek_organisation_invitation('not-a-uuid');
    assert v_n = 0, 'F: a malformed token did not return an empty result';
    select count(*) into v_n from public.peek_organisation_invitation(gen_random_uuid()::text);
    assert v_n = 0, 'F: an unknown token did not return an empty result';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation('not-a-uuid');
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: accept swallowed a malformed token';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_dead);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: accept honoured a revoked invitation';

    -- Expired: mint with a past expiry, then check both halves.
    perform pg_temp.become(v_admin);
    v_dead := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() - interval '1 minute', null);
    perform pg_temp.become(v_other);
    select count(*) into v_n from public.peek_organisation_invitation(v_dead);
    assert v_n = 0, 'F: peek returned an expired invitation';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_dead);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: accept honoured an expired invitation';

    -- G. A non-admin can neither mint nor revoke.
    perform pg_temp.become(v_late);          -- an active plain member
    v_raised := false;
    begin
        perform public.create_organisation_invitation(
            v_org, 'admin'::public.organisation_role, now() + interval '1 day', 1);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'G: a plain member minted an invitation';
    perform pg_temp.become(v_admin);
    v_token2 := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', null);
    perform pg_temp.become(v_late);
    v_raised := false;
    begin
        perform public.revoke_organisation_invitation(v_token2);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'G: a plain member revoked an invitation';

    -- H. Accepting does not silently change an existing member's role. v_token2 is
    --    a reusable 'member' invitation; the admin accepting it stays an admin.
    perform pg_temp.become(v_admin);
    perform public.accept_organisation_invitation(v_token2);
    select m.role into v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_admin;
    assert v_role = 'admin', 'H: accepting a member invitation demoted an existing admin';

    -- I. Removal, and reinstatement only by a POST-removal invitation.
    perform public.remove_organisation_member(v_org, v_late);
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'I: removal did not stamp removed';
    perform pg_temp.become(v_late);
    assert not public.is_organisation_admin(v_org), 'I: removed member still admits';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_token2);   -- minted BEFORE the removal
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I: a removed account self-rejoined on a pre-removal token';
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'I: a refused rejoin still mutated the membership row';

    perform pg_temp.become(v_admin);
    v_token3 := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_late);
    perform public.accept_organisation_invitation(v_token3);       -- minted AFTER the removal
    select m.state, m.removed_at into v_state, v_joined
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'active', 'I: a fresh invitation did not reinstate the removed account';
    assert v_joined is null, 'I: reinstatement left removed_at stamped';

    -- J. Both admin reads are gated, and return empty rather than raising.
    perform pg_temp.become(v_admin);
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 2, 'J: admin should see both membership rows, got ' || v_n;
    select count(*) into v_n from public.list_organisation_invitations(v_org);
    assert v_n >= 1, 'J: admin sees no invitations';
    perform pg_temp.become(v_other);
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 0, 'J: a stranger saw organisation members';
    select count(*) into v_n from public.list_organisation_invitations(v_org);
    assert v_n = 0, 'J: a stranger saw organisation invitations';

    -- K. The last active admin is protected on both paths.
    perform pg_temp.become(v_admin);
    v_raised := false;
    begin
        perform public.set_organisation_role(v_org, v_admin, 'member'::public.organisation_role);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'K: the last active admin was demoted';
    v_raised := false;
    begin
        perform public.remove_organisation_member(v_org, v_admin);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'K: the last active admin was removed';

    -- The tables stay deny-all.
    assert not has_table_privilege('authenticated', 'public.organisation_invitation', 'SELECT'),
        'K: authenticated can select organisation_invitation directly';

    raise notice '0105 organisation invitation: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0105_organisation_invitation.test.sql
```
Expected: FAIL at case A with `function public.create_organisation_invitation(uuid, organisation_role, timestamp with time zone, integer) does not exist`, and a non-zero exit. The arguments are cast in the test precisely so the error names the signature rather than rendering unresolved literals as `unknown`.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0105_organisation_invitation.sql`:

```sql
-- 0105_organisation_invitation.sql
--
-- ADR-0055 — the organisation invitation. Founder decision, 2026-07-27: an
-- organisation invitee does NOT need an existing account. The invitee receives a
-- link, registers if they have not already, and then presents the token; binding
-- happens at accept time from auth.uid(). This replaces the earlier
-- invite-by-account-id design, which could not express a school inviting four
-- hundred parents who have never installed myClick.
--
-- Shape mirrored from public.invite (0016_clicks_read_and_durable_invite.sql):
-- the row id IS the shareable bearer token, deny-all RLS with zero policies, and
-- no invitee column of any kind. What is NOT mirrored is the Click's crypto
-- scaffolding — no inviter_name_ciphertext (sealed under a group key that does
-- not exist here, and already dead even for Clicks) and no pending-name path.
--
-- Table only; the functions live in supabase/schema/functions (ADR-0050).

create table if not exists public.organisation_invitation (
    -- The id IS the shareable invitation token: a random, unguessable uuid. The
    -- holder presents it to peek_organisation_invitation /
    -- accept_organisation_invitation; revoke_organisation_invitation kills it.
    -- There is deliberately no separate token column, and no invitee column: no
    -- email, no phone, no accepted_by, no used_at. Nothing at mint time
    -- identifies who the invitation is for.
    id              uuid primary key default gen_random_uuid(),
    organisation_id uuid not null references public.organisation (id) on delete cascade,
    created_by      uuid not null references public.account (id) on delete cascade,
    -- The OFFERED role. Accepting takes it on a fresh join only; an existing
    -- member's role is never changed by presenting a token (set_organisation_role
    -- is the admin path).
    role            public.organisation_role not null default 'member',
    expiry          timestamptz not null,
    -- null = unlimited (a reusable cohort link). Unlike the Click's create_invite,
    -- which never writes this column and leaves the enforcement path dead,
    -- create_organisation_invitation defaults it to 1 so a link handed to one
    -- person is single-use.
    max_uses        integer,
    used_count      integer not null default 0,
    -- null = live; revoke_organisation_invitation stamps it.
    revoked_at      timestamptz,
    created_at      timestamptz not null default now(),
    constraint organisation_invitation_max_uses_positive
        check (max_uses is null or max_uses > 0)
);

create index if not exists organisation_invitation_org_idx
    on public.organisation_invitation (organisation_id);

alter table public.organisation_invitation enable row level security;
revoke all on public.organisation_invitation from anon, authenticated;

comment on table public.organisation_invitation is
    'ADR-0055 — durable, revocable, redemption-tracked organisation invitation. The row id IS the shareable bearer token; possession is the whole of the authorisation. Names no invitee: binding happens at accept time from auth.uid(), so somebody with no account when the link was sent can register and then present it. Deny-all RLS, RPC-only access.';
```

- [ ] **Step 4: Write create_organisation_invitation**

Create `supabase/schema/functions/create_organisation_invitation.sql`:

```sql
-- public.create_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- create_organisation_invitation(organisation_id, role, expiry, max_uses)
--   -> the token, as text
--
-- The PROPOSE half of the two-sided grant. Admin-gated: unlike the Click's
-- create_invite, which was widened to is_member by 0061, admission to a
-- commercial entity is not a peer act — and the same gate applies to the revoke
-- half, so nobody can mint an invitation they cannot subsequently kill.
--
-- NOT idempotent, by design and matching create_invite: every call mints a new
-- row and returns a new token. There is no "reuse the live invitation" path,
-- because two admins sharing a cohort link must be able to revoke independently.
--
-- max_uses defaults to 1 (single-use, the staff case). Pass NULL for a reusable
-- cohort link (the four-hundred-parents case).
-- ---------------------------------------------------------------------------
create or replace function public.create_organisation_invitation(
    p_organisation_id uuid,
    p_role            public.organisation_role default 'member',
    p_expiry          timestamptz default (now() + interval '7 days'),
    p_max_uses        integer default 1
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_token uuid;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'create_organisation_invitation: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;
    if p_expiry is null then
        raise exception 'create_organisation_invitation: expiry must be non-null';
    end if;
    if p_max_uses is not null and p_max_uses < 1 then
        raise exception 'create_organisation_invitation: max_uses must be null (unlimited) or >= 1';
    end if;

    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses)
    values
        (p_organisation_id, auth.uid(), coalesce(p_role, 'member'), p_expiry, p_max_uses)
    returning id into v_token;

    -- The token itself is NEVER audited: the audit log is readable by more eyes
    -- than the invitation is, and a logged bearer token is a live credential.
    perform public._audit_append(
        null, 'organisation.invitation_created', 'organisation', p_organisation_id,
        jsonb_build_object('role', coalesce(p_role, 'member'), 'max_uses', p_max_uses)
    );

    return v_token::text;
end;
$$;

comment on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer) is
    'ADR-0055 — mints a durable, revocable organisation invitation and returns the row id as the shareable token. Admin-gated on both mint and revoke. max_uses defaults to 1; NULL means a reusable cohort link. Names no invitee: binding happens at accept time.';

revoke execute on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer) from public, anon;
grant execute on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer)  to authenticated;
```

- [ ] **Step 5: Write peek_organisation_invitation**

Create `supabase/schema/functions/peek_organisation_invitation.sql`:

```sql
-- public.peek_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- peek_organisation_invitation(token) -> zero or one row
--
-- Preview before joining. NO membership gate — the invitee is not a member yet,
-- so no gate could apply: a live token IS the authorisation.
--
-- FAILURE IS AN EMPTY RESULT, NEVER AN EXCEPTION. Invalid, unknown, malformed,
-- expired, revoked and used-up all return zero rows, exactly as peek_invite does.
-- A preview must not let a caller distinguish "wrong token" from "expired token".
--
-- WHY plpgsql RATHER THAN language sql. An organisation token arrives from a web
-- URL, so it can be arbitrary text. peek_invite casts straight to uuid and a
-- malformed token therefore raises 22P02 invalid_text_representation — a real
-- error where the contract promises silence. The shape guard below is checked
-- BEFORE the cast, which a WHERE-clause regex could not guarantee.
--
-- THE NAME IS THE REAL NAME. peek_invite returns a derived 'Click <id-stub>'
-- placeholder only because click.name became ciphertext (0023) and a non-member
-- holds no group key (0024). An organisation name is plaintext business
-- information and is the entire point of previewing an invitation. Do not copy
-- the placeholder here.
-- ---------------------------------------------------------------------------
create or replace function public.peek_organisation_invitation(p_invitation_token text)
returns table (
    organisation_id   uuid,
    organisation_name text,
    offered_role      public.organisation_role,
    member_count      integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
    if p_invitation_token is null
       or p_invitation_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        return;   -- not a well-formed token: empty result, never an exception
    end if;

    return query
    select o.id,
           o.name,
           i.role,
           (select count(*)::integer
              from public.organisation_membership m
             where m.organisation_id = o.id and m.state = 'active')
      from public.organisation_invitation i
      join public.organisation o on o.id = i.organisation_id
     -- The liveness predicate. accept_organisation_invitation re-checks this
     -- identical set and raises on each clause; keep the two in step.
     where i.id = p_invitation_token::uuid
       and i.revoked_at is null
       and i.expiry >= now()
       and (i.max_uses is null or i.used_count < i.max_uses)
       and o.state = 'active';
end;
$$;

comment on function public.peek_organisation_invitation(text) is
    'ADR-0055 — previews an organisation invitation before joining. No membership gate: a live token is the authorisation. Returns the REAL organisation name (an organisation is outside the encryption boundary; the Click id-stub placeholder is a group-key workaround and is not copied). Invalid, malformed, expired, revoked or used-up all yield ZERO ROWS, never an exception.';

revoke execute on function public.peek_organisation_invitation(text) from public, anon;
grant execute on function public.peek_organisation_invitation(text)  to authenticated;
```

- [ ] **Step 6: Write accept_organisation_invitation**

Create `supabase/schema/functions/accept_organisation_invitation.sql`:

```sql
-- public.accept_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- accept_organisation_invitation(token) -> organisation id
--
-- The ACCEPT half. THIS IS WHERE BINDING HAPPENS: the invitation row names
-- nobody, so the membership is created here, once, from auth.uid() at accept
-- time. That is what lets somebody who had no account when the link was sent
-- register first and then present it. The invitation row only ever learns that
-- SOMEONE redeemed (used_count), never who.
--
-- Loud where the peek is silent: every clause of the peek's liveness predicate
-- raises here with its own message.
--
-- A REMOVED ACCOUNT CANNOT SELF-REJOIN on a token minted before the removal —
-- that would let a departed staffer walk back in on a stale link. A FRESH
-- invitation, minted after the removal, does reinstate them: the admin's act of
-- minting it IS the reinstatement decision, and the two-sided discipline holds.
--
-- Idempotent: an already-active member re-presenting a token is a no-op that
-- returns the same organisation id and does not re-count the redemption.
-- ---------------------------------------------------------------------------
create or replace function public.accept_organisation_invitation(p_invitation_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account     uuid := auth.uid();
    v_invitation  public.organisation_invitation%rowtype;
    v_org_state   public.organisation_state;
    v_prior_state public.organisation_member_state;
    v_removed_at  timestamptz;
    v_inserted    boolean;
begin
    if v_account is null then
        raise exception 'accept_organisation_invitation: no authenticated principal';
    end if;
    if p_invitation_token is null
       or p_invitation_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'accept_organisation_invitation: invalid invitation';
    end if;

    select * into v_invitation
      from public.organisation_invitation
     where id = p_invitation_token::uuid;
    if not found then
        raise exception 'accept_organisation_invitation: invalid invitation';
    end if;
    if v_invitation.revoked_at is not null then
        raise exception 'accept_organisation_invitation: invitation revoked';
    end if;
    if v_invitation.expiry < now() then
        raise exception 'accept_organisation_invitation: invitation expired';
    end if;
    if v_invitation.max_uses is not null
       and v_invitation.used_count >= v_invitation.max_uses then
        raise exception 'accept_organisation_invitation: invitation fully used';
    end if;

    select o.state into v_org_state
      from public.organisation o where o.id = v_invitation.organisation_id;
    if v_org_state is distinct from 'active' then
        raise exception 'accept_organisation_invitation: organisation % is not active',
            v_invitation.organisation_id;
    end if;

    select m.state, m.removed_at into v_prior_state, v_removed_at
      from public.organisation_membership m
     where m.organisation_id = v_invitation.organisation_id
       and m.account_id = v_account;

    if v_prior_state = 'removed'
       and v_removed_at is not null
       and v_invitation.created_at <= v_removed_at then
        raise exception 'accept_organisation_invitation: this account was removed from % and the invitation predates the removal',
            v_invitation.organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    -- THE BIND. Fresh joins take the offered role; an EXISTING member's role is
    -- deliberately absent from the DO UPDATE, so presenting a 'member' link can
    -- never demote an admin. joined_at is likewise not re-stamped.
    insert into public.organisation_membership
        (organisation_id, account_id, role, state, joined_at)
    values
        (v_invitation.organisation_id, v_account, v_invitation.role, 'active', now())
    on conflict (organisation_id, account_id) do update
        set state      = 'active',
            removed_at = null
    returning (xmax = 0) into v_inserted;

    -- Count a redemption on a genuinely new membership (xmax = 0 => INSERT) or on
    -- a reinstatement. A no-op re-accept counts nothing, so used_count means
    -- "distinct accounts that ever joined on this token", not "attempts".
    if v_inserted or v_prior_state = 'removed' then
        update public.organisation_invitation
           set used_count = used_count + 1
         where id = v_invitation.id;

        perform public._audit_append(
            null, 'organisation.member_joined', 'organisation', v_invitation.organisation_id,
            jsonb_build_object('account_id', v_account,
                               'role', v_invitation.role,
                               'reinstated', v_prior_state = 'removed')
        );
    end if;

    return v_invitation.organisation_id;
end;
$$;

comment on function public.accept_organisation_invitation(text) is
    'ADR-0055 — redeems an organisation invitation token and returns the organisation id. The ONLY place an invitee is bound: the membership is minted here from auth.uid() at accept time, so somebody with no account when the link was sent can register first. A removed account cannot self-rejoin on a pre-removal token; a fresh invitation reinstates. Idempotent.';

revoke execute on function public.accept_organisation_invitation(text) from public, anon;
grant execute on function public.accept_organisation_invitation(text)  to authenticated;
```

- [ ] **Step 7: Write revoke_organisation_invitation and list_organisation_invitations**

Create `supabase/schema/functions/revoke_organisation_invitation.sql`:

```sql
-- public.revoke_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- revoke_organisation_invitation(token)
-- Admin-gated kill switch. Idempotent: re-revoking matches zero rows, raises
-- nothing, and preserves the ORIGINAL revoked_at stamp. A revoked invitation
-- fails peek (silently) and accept (loudly).
-- ---------------------------------------------------------------------------
create or replace function public.revoke_organisation_invitation(p_invitation_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org uuid;
begin
    if p_invitation_token is null
       or p_invitation_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'revoke_organisation_invitation: invalid invitation';
    end if;

    select organisation_id into v_org
      from public.organisation_invitation
     where id = p_invitation_token::uuid;
    if not found then
        raise exception 'revoke_organisation_invitation: invalid invitation';
    end if;
    if not public.is_organisation_admin(v_org) then
        raise exception 'revoke_organisation_invitation: caller is not an admin of %', v_org
            using errcode = 'insufficient_privilege';
    end if;

    update public.organisation_invitation
       set revoked_at = now()
     where id = p_invitation_token::uuid
       and revoked_at is null;   -- idempotent: re-revoke is a no-op
end;
$$;

comment on function public.revoke_organisation_invitation(text) is
    'ADR-0055 — revokes an organisation invitation (admin-gated, idempotent). Unlike the Click pair, mint and revoke carry the SAME gate, so nobody can create an invitation they cannot kill.';

revoke execute on function public.revoke_organisation_invitation(text) from public, anon;
grant execute on function public.revoke_organisation_invitation(text)  to authenticated;
```

Create `supabase/schema/functions/list_organisation_invitations.sql`:

```sql
-- public.list_organisation_invitations
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_invitations(organisation_id)
-- The portal's outstanding-invitations view. This is what replaces the 'invited'
-- membership state a bearer token cannot produce: the answer to "who have we
-- invited and not heard back from" is a list of live invitations, not a list of
-- half-joined people.
--
-- Returns invitation_id, which IS the token. That is deliberate: an admin who
-- minted a link needs to re-share or revoke it, and the gate below already
-- restricts this to admins of that organisation.
--
-- Admin-gated INSIDE the query: a non-admin gets an empty result rather than an
-- error, matching list_pending_capture_requests.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_invitations(p_organisation_id uuid)
returns table (
    invitation_id uuid,
    offered_role  public.organisation_role,
    expiry        timestamptz,
    max_uses      integer,
    used_count    integer,
    revoked_at    timestamptz,
    created_at    timestamptz,
    created_by    uuid
)
language sql
stable
security definer
set search_path = ''
as $$
    select i.id, i.role, i.expiry, i.max_uses, i.used_count,
           i.revoked_at, i.created_at, i.created_by
      from public.organisation_invitation i
     where i.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by i.created_at desc;
$$;

comment on function public.list_organisation_invitations(uuid) is
    'ADR-0055 — the admin view of outstanding organisation invitations, replacing the invited-member list a bearer token cannot produce. Returns the token itself so an admin can re-share or revoke. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_invitations(uuid) from public, anon;
grant execute on function public.list_organisation_invitations(uuid)  to authenticated;
```

- [ ] **Step 8: Write set_organisation_role, remove_organisation_member and list_organisation_members**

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
    account_id uuid,
    role       public.organisation_role,
    state      public.organisation_member_state,
    joined_at  timestamptz,
    removed_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id, m.role, m.state, m.joined_at, m.removed_at
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by m.joined_at;
$$;

comment on function public.list_organisation_members(uuid) is
    'ADR-0055 — the admin roster read. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_members(uuid) from public, anon;
grant execute on function public.list_organisation_members(uuid)  to authenticated;
```

- [ ] **Step 9: Register the eight function files in `supabase/config.toml`**

Six are `language plpgsql` and belong in the first group: `accept_organisation_invitation.sql`, `create_organisation_invitation.sql`, `peek_organisation_invitation.sql`, `remove_organisation_member.sql`, `revoke_organisation_invitation.sql`, `set_organisation_role.sql`. Two are `language sql` and belong in the second: `list_organisation_invitations.sql`, `list_organisation_members.sql`.

Note that `peek_organisation_invitation` is `plpgsql` even though its Click counterpart `peek_invite` is `language sql` — the token-shape guard has to run before the uuid cast, which a `language sql` body cannot express. That also means it carries no topological ordering constraint at all.

Place the eight lines, then let the sync check decide the exact positions:

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`.

- [ ] **Step 10: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f supabase/migrations/0104_organisation_foundation.sql
psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f supabase/migrations/0105_organisation_invitation.sql
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0105_organisation_invitation.test.sql
```
Expected: PASS, ending with `NOTICE: 0105 organisation invitation: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 11: Commit**

```bash
git add supabase/config.toml supabase/migrations/0105_organisation_invitation.sql supabase/schema/functions/create_organisation_invitation.sql supabase/schema/functions/peek_organisation_invitation.sql supabase/schema/functions/accept_organisation_invitation.sql supabase/schema/functions/revoke_organisation_invitation.sql supabase/schema/functions/list_organisation_invitations.sql supabase/schema/functions/set_organisation_role.sql supabase/schema/functions/remove_organisation_member.sql supabase/schema/functions/list_organisation_members.sql supabase/tests/0105_organisation_invitation.test.sql
git commit -m "feat(org): token-based organisation invitations, mirroring the Click invite machinery"
```

---

### Task 3: Organisation-owned seats

**Files:**
- Create: `supabase/migrations/0106_organisation_owned_seats.sql`
- Modify: `supabase/schema/functions/is_licence_owner.sql`
- Modify: `supabase/schema/functions/_licence_applies_to_click.sql`
- Create: `supabase/schema/functions/sync_organisation_subscription.sql`
- Create: `supabase/schema/functions/list_organisation_seats.sql`
- Test: `supabase/tests/0106_organisation_owned_seats.test.sql`

**Interfaces:**
- Consumes: `public.is_organisation_admin(uuid)` from Task 1, the invitation RPCs from Task 2; existing `public.subscription`, `public.licence`, `public.assign_licence(uuid, uuid)`, `public.accept_licence(uuid)`, `public.revoke_licence(uuid)`, `public.create_click(text, public.click_category)`, `public.create_invite(uuid, timestamptz, text)`, `public.join_click(text)`, `public.accept_capture(uuid)`.
- Produces:
  - `public.licence_product` enum: `photographer | streaming`
  - `public.licence.product` column, `public.licence.organisation_id` column, `public.subscription.organisation_id` column
  - `public.is_licence_owner(p_licence_id uuid) returns boolean` — now also true for an admin of the owning organisation
  - `public._licence_applies_to_click(p_account_id uuid, p_click_id uuid) returns boolean` — the paid arm now requires `product = 'photographer'`
  - `public.sync_organisation_subscription(p_organisation_id uuid, p_external_ref text, p_photographer_seats int, p_streaming_seats int, p_tier text, p_renews_at timestamptz) returns uuid`
  - `public.list_organisation_seats(p_organisation_id uuid) returns table(licence_id uuid, product public.licence_product, assignee_id uuid)`

The existing `owner_id` columns become nullable, with a check that exactly one owner is set. Every existing row keeps an account owner and is backfilled `product = 'photographer'`, because every seat that exists today is a capture seat.

**Adding a product axis silently escalates receive seats into capture seats, and that must be closed in the same task that opens it.** `_licence_applies_to_click` grants capture on **any** `kind = 'paid'` row assigned to the account, with no product predicate. `accept_capture` is granted to `authenticated` and gated only on membership, so the moment a `streaming` seat exists, a sponsored parent admitted to any Click can call `accept_capture` and self-grant `can_capture` — a receive-only R49 licence buying the R99 photographer role, in every Click they are a member of. The predicate is therefore rebuilt here, in place, from its true-latest definition (`0007_clicks_membership_optin.sql`), adding `product = 'photographer'` to the paid arm. Task 5's test asserts the escalation is actually closed; this task's test asserts a real photographer seat still works, so the tightening cannot go too far unnoticed.

**Apply order matters for this one file.** `_licence_applies_to_click` references `l.product`, which migration 0106 creates. Both the CI bootstrap and the CLI seed path apply every migration before the canonical function set, so a from-zero replay is fine — but a deploy that applies functions ahead of migrations would fail loudly with `column l.product does not exist`. That is the correct failure (no silent fallbacks); just do not be surprised by it.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0106_organisation_owned_seats.test.sql`:

```sql
-- 0106_organisation_owned_seats.test.sql
--
-- Contract under test:
--   A. sync_organisation_subscription mints the right seat counts per product.
--   B. It is idempotent on (provider, external_ref) — a replay does not duplicate.
--   C. An organisation ADMIN passes is_licence_owner for an org-owned seat;
--      a plain member and a stranger do not.
--   D. An admin can assign an org seat, and the assignee can accept it.
--   E. Reducing the seat count reclaims only UNASSIGNED seats.
--   F. A non-admin cannot sync the organisation's subscription.
--   G. REGRESSION on the capture-escalation fix: adding product='photographer' to
--      the paid arm of _licence_applies_to_click must not break the thing it is
--      supposed to allow. A staffer holding an org PHOTOGRAPHER seat can still
--      accept_capture in a school Click. (The negative half — a streaming seat
--      must NOT admit — is asserted in 0108, where a sponsored parent exists.)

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
    v_token  text;
    v_sub    uuid;
    v_sub2   uuid;
    v_lic    uuid;
    v_click  uuid;
    v_ctok   text;
    v_cap    boolean;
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
    v_token := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_staff);
    perform public.accept_organisation_invitation(v_token);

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

    -- G. A real photographer seat still admits capture. The staffer accepted
    --    v_lic (an org photographer seat) in case D. Put them in a SCHOOL Click
    --    so the free_personal arm (family-category only) cannot mask the result:
    --    if this passes, it passed on the paid+photographer arm and nothing else.
    perform pg_temp.become(v_admin);
    v_click := public.create_click(encode('greenfield-3b'::bytea, 'base64'), 'school');
    v_ctok  := public.create_invite(v_click, now() + interval '1 day', null);
    perform pg_temp.become(v_staff);
    perform public.join_click(v_ctok);
    perform public.accept_capture(v_click);
    select m.can_capture into v_cap from public.membership m
      where m.click_id = v_click and m.account_id = v_staff;
    assert v_cap, 'G: an org photographer seat no longer admits capture';

    raise notice '0106 organisation owned seats: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0106_organisation_owned_seats.test.sql
```
Expected: FAIL at case A with `function public.sync_organisation_subscription(...) does not exist`, and a non-zero exit. Note that this is the first failure, **not** `column l.organisation_id does not exist`: the `sync_organisation_subscription` call runs before any statement that touches `l.organisation_id`, so the missing function is what aborts the block. Postgres renders the unresolved literal arguments as `unknown` in that message.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0106_organisation_owned_seats.sql`:

```sql
-- 0106_organisation_owned_seats.sql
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

- [ ] **Step 5: Rebuild _licence_applies_to_click and close the capture escalation**

Replace the function body in `supabase/schema/functions/_licence_applies_to_click.sql`, keeping the file's existing ADR-0050 header block above it. The base is its true-latest definition (`0007_clicks_membership_optin.sql` — it has been defined exactly once and never revised), and the **only** change is the `product` predicate on the paid arm:

```sql
-- ---------------------------------------------------------------------------
-- _licence_applies_to_click(account_id, click_id) — internal helper.
--   The deferred capture-licence rule (§6.1): does the account hold a licence
--   APPLICABLE to this Click?
--     * paid PHOTOGRAPHER (assigned to, or owned by, the account) → any Click.
--     * free_personal (owned by the account) → family-category Click only.
--
--   ADR-0055: the product predicate on the paid arm is load-bearing, not tidying.
--   Before migration 0106 every paid seat was a capture seat, so `kind = 'paid'`
--   was a complete test. It is not any more. A school-sponsored parent holds a
--   paid STREAMING seat — a receive-only R49 licence — and accept_capture is
--   granted to `authenticated` and gated only on membership. Without this
--   predicate that parent could self-grant can_capture in every Click they
--   belong to, buying the R99 photographer role for R49. Removing this line
--   re-opens a privilege escalation; it is not a performance filter.
--
--   Existing rows are unaffected: 0106 backfills product = 'photographer' for
--   every seat that predates it, because every seat that predates it is a
--   capture seat.
--   SECURITY DEFINER helper, search_path-pinned, internal (no client grant).
-- ---------------------------------------------------------------------------
create or replace function public._licence_applies_to_click(
    p_account_id uuid,
    p_click_id   uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_category public.click_category;
begin
    select c.category into v_category from public.click c where c.id = p_click_id;
    if v_category is null then
        return false;
    end if;

    -- A paid PHOTOGRAPHER licence assigned to (or owned by) the account applies
    -- to any Click. A paid STREAMING licence applies to none: it is a receive
    -- entitlement and confers no capture right anywhere.
    if exists (
        select 1 from public.licence l
        where l.kind = 'paid'
          and l.product = 'photographer'
          and (l.assignee_id = p_account_id or l.owner_id = p_account_id)
    ) then
        return true;
    end if;

    -- A free_personal licence applies only to a family-category Click.
    if v_category = 'family' and exists (
        select 1 from public.licence l
        where l.kind = 'free_personal'
          and l.owner_id = p_account_id
    ) then
        return true;
    end if;

    return false;
end;
$$;

comment on function public._licence_applies_to_click(uuid, uuid) is
    'data-model.md §6.1 / ADR-0055 — the deferred capture-licence rule: paid PHOTOGRAPHER (any Click), free_personal (family-category Click only). A paid STREAMING seat confers no capture right anywhere; without that predicate a sponsored parent could self-grant can_capture through accept_capture.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- _licence_applies_to_click is an internal helper: revoked from all client
-- roles (only the SECURITY DEFINER callers above invoke it).
-- ===========================================================================
revoke execute on function public._licence_applies_to_click(uuid, uuid)        from public, anon, authenticated;
```

- [ ] **Step 6: Write sync_organisation_subscription and list_organisation_seats**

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

- [ ] **Step 7: Register the two new function files in `supabase/config.toml`**

`sync_organisation_subscription.sql` is `language plpgsql` and belongs in the first group; `list_organisation_seats.sql` is `language sql` and belongs in the second. `is_licence_owner.sql` and `_licence_applies_to_click.sql` are already listed — they were edited in place, so nothing about their registration changes.

`is_licence_owner` now calls `is_organisation_admin` and both are `language sql`, so ordering between them is real. It is also handled: `apply-order` topologically sorts the SQL group and placed `is_organisation_admin.sql` first when Task 1 added it. Confirm with the sync check rather than by reading the list:

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`.

- [ ] **Step 8: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

for m in 0104_organisation_foundation 0105_organisation_invitation 0106_organisation_owned_seats; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "supabase/migrations/${m}.sql"
done
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0106_organisation_owned_seats.test.sql
```
Expected: PASS, ending with `NOTICE: 0106 organisation owned seats: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 9: Run the existing commercial and capture regression tests**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

for t in supabase/tests/0096_stream_subscription_owner_immutable.test.sql \
         supabase/tests/0061_create_invite_member_gated.test.sql; do
  echo "--- $t"
  psql "$DB_URL" -v ON_ERROR_STOP=1 -f "$t" || { echo "FAILED: $t"; exit 1; }
done
```
Expected: both PASS. Relaxing `owner_id` to nullable must not have broken the personal subscription path, and tightening `_licence_applies_to_click` must not have broken the Click invite path.

- [ ] **Step 10: Commit**

```bash
git add supabase/config.toml supabase/migrations/0106_organisation_owned_seats.sql supabase/schema/functions/is_licence_owner.sql supabase/schema/functions/_licence_applies_to_click.sql supabase/schema/functions/sync_organisation_subscription.sql supabase/schema/functions/list_organisation_seats.sql supabase/tests/0106_organisation_owned_seats.test.sql
git commit -m "feat(org): organisation-owned subscriptions and seats with a product axis; close the streaming-seat capture escalation"
```

---

### Task 4: The organisation Flow pool

**Files:**
- Create: `supabase/migrations/0107_organisation_flow_pool.sql`
- Create: `supabase/schema/functions/_flow_pool_for_publisher.sql`
- Modify: `supabase/schema/functions/_flow_debit.sql`
- Test: `supabase/tests/0107_organisation_flow_pool.test.sql`

**Interfaces:**
- Consumes: `public.licence` with `organisation_id` and `product` from Task 3; the existing `public.flow_usage_period` and `public._flow_debit(uuid, bigint)`.
- Produces:
  - `public.organisation_flow_period` table: `organisation_id, period_start, bytes_used, updated_at`
  - `public._flow_pool_for_publisher(p_account uuid) returns uuid` — the owning organisation, or NULL for a personal publisher
  - `public._flow_debit(p_account uuid, p_bytes bigint) returns void` — now routes to the organisation pool when one applies

The delivery gate `fetch_stream_blob_ciphertext` is **not** edited. `_flow_debit` is the stable seam its own comment promised, and routing happens inside it.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0107_organisation_flow_pool.test.sql`:

```sql
-- 0107_organisation_flow_pool.test.sql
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
    v_tok1  text;
    v_tok2  text;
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
    v_tok1 := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    v_tok2 := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_p1); perform public.accept_organisation_invitation(v_tok1);
    perform pg_temp.become(v_p2); perform public.accept_organisation_invitation(v_tok2);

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

    raise notice '0107 organisation flow pool: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0107_organisation_flow_pool.test.sql
```
Expected: FAIL at case B with `relation "public.organisation_flow_period" does not exist`, and a non-zero exit. Case A passes in the red phase and is supposed to: `_flow_debit` already exists and already writes the personal period, so A is asserting the behaviour this task must **preserve**, not the behaviour it adds.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0107_organisation_flow_pool.sql`:

```sql
-- 0107_organisation_flow_pool.sql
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

`_flow_pool_for_publisher.sql` is `language sql` and belongs in the second group. Its only caller, `_flow_debit.sql`, is `language plpgsql` and resolves references at runtime, so it imposes no ordering constraint either way. `_flow_debit.sql` is already listed — it was edited in place.

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`.

- [ ] **Step 7: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

for m in 0104_organisation_foundation 0105_organisation_invitation \
         0106_organisation_owned_seats 0107_organisation_flow_pool; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "supabase/migrations/${m}.sql"
done
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0107_organisation_flow_pool.test.sql
```
Expected: PASS, ending with `NOTICE: 0107 organisation flow pool: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 8: Commit**

```bash
git add supabase/config.toml supabase/migrations/0107_organisation_flow_pool.sql supabase/schema/functions/_flow_pool_for_publisher.sql supabase/schema/functions/_flow_debit.sql supabase/tests/0107_organisation_flow_pool.test.sql
git commit -m "feat(org): organisation flow pool routed through the existing _flow_debit seam"
```

---

### Task 5: Sponsored receive entitlement

**Files:**
- Create: `supabase/migrations/0108_organisation_sponsored_receive.sql`
- Create: `supabase/schema/functions/_enqueue_account_notice.sql`
- Create: `supabase/schema/functions/_release_sponsored_receive.sql`
- Create: `supabase/schema/functions/sponsor_stream_seat.sql`
- Create: `supabase/schema/functions/withdraw_stream_sponsorship.sql`
- Modify: `supabase/schema/functions/revoke_licence.sql`
- Modify: `supabase/schema/functions/transfer_licence.sql`
- Modify: `supabase/schema/functions/assign_licence.sql`
- Test: `supabase/tests/0108_organisation_sponsored_receive.test.sql`

**Interfaces:**
- Consumes: `public.is_organisation_admin(uuid)` from Task 1, org streaming seats from Task 3; the existing `public.stream_entitlement`, `public._stream_entitlement_admits(uuid)`, `public.accept_capture(uuid)`, `public._audit_append(...)`.
- Produces:
  - `public.stream_entitlement.sponsoring_organisation_id` column
  - `public.account_notice_delivery` table — the owed-notice outbox
  - `public._enqueue_account_notice(p_account_id uuid, p_kind text, p_channel text, p_organisation_id uuid, p_licence_id uuid, p_actor_account_id uuid) returns integer` — internal, granted to nobody
  - `public._release_sponsored_receive(p_licence_id uuid, p_previous_assignee uuid) returns integer` — internal, granted to nobody
  - `public.sponsor_stream_seat(p_licence_id uuid, p_account_id uuid) returns void`
  - `public.withdraw_stream_sponsorship(p_licence_id uuid) returns void`
  - `public.revoke_licence(uuid)`, `public.transfer_licence(uuid, uuid)`, `public.assign_licence(uuid, uuid)` — unchanged signatures, now releasing the entitlement with the seat

The existing `school_sponsored` value of `stream_entitlement_source` is reused; no new enum value. This is the one place where one account's action writes another account's entitlement, so the gate is written first and tested hardest.

#### The seat-return hole this task closes

`revoke_licence` and `transfer_licence` free or re-point a seat without touching `stream_entitlement`. There is no trigger on `public.licence`, and `_stream_entitlement_admits` gates on `status` alone. The consequences are concrete:

- **Revoke, then re-sponsor.** Revoking a sponsored seat leaves the parent's entitlement `active`. Sponsoring the freed seat to somebody else lights up a second live entitlement. Repeat, and **one billed seat backs an unlimited number of active entitlements**.
- **Transfer.** Re-pointing a sponsored seat leaves the *old* assignee entitled and makes the new one entitled too.
- **Assign over an existing assignee.** `assign_licence` has the same shape as `transfer_licence` and the same hole. The blocker named three paths; this is the fourth, found while closing them, and it is closed by the same helper rather than left as a known gap.

All four now route through **one** helper, `_release_sponsored_receive`, so the entitlement always follows the seat and there is a single place to read the rule.

#### The lapse is silent in-app, but the parent is told by email

Founder decision, 2026-07-27. When a sponsored streaming seat is freed by any path, the parent's receive entitlement lapses **without an interactive prompt** — no modal, no blocking dialogue, nothing that makes a school's administrative act feel like the parent's problem. But a notification is **owed** to them, explaining what happened and who did it.

Slice 1 has no email provider — none exists anywhere in the backend; the only SMTP in the repo is Supabase auth's own magic-link delivery. So the honest structure is: **enqueue a durable owed-notice row now, and let slice 2's email delivery drain it.** No SMTP call is invented here, and the requirement is not quietly dropped either.

`public.account_notice_delivery` is a faithful copy of the existing outbox idiom (`approval_notification_delivery` in 0063, `stream_notification_delivery` in 0065) — the same seven lifecycle columns, the same four states, the same three indexes, the same `on conflict ... do update` re-arm. Three things differ, each for a stated reason:

1. **It is account-keyed, not device-keyed.** Both existing outboxes have `push_token_id uuid **not null**`, so an account with no registered device gets **zero** owed rows. The parent whose sponsorship lapsed is precisely the person who may have no myClick device — that is *why* the channel is email. Reusing either table means dropping a NOT NULL on a security-reviewed table, and the live-unique index leads with `push_token_id`, so under Postgres' default `NULLS DISTINCT` the ON CONFLICT re-arm would silently stop firing and every withdrawal would write another row.
2. **It carries a `channel` column, checked at exactly `('email')`.** Widening it later is a one-line constraint swap. Pretending to support channels we cannot send is the dishonest version.
3. **It holds no email address, ever.** By standing posture no address is persisted in the app schema; `auth.users` is the only holder, read on demand inside a `SECURITY DEFINER` body (`get_account_id_by_email`, 0072, service-role only; `admin_member_verified_emails`, 0081, which was held at the merge gate as posture-cracking and carries its own ADR, PROTOCOL note and DPIA note). The owed row keys on `target_account_id`; resolving the address is the deferred claim RPC's job and needs its own sign-off.

**`claim_*`, `mark_*` and the edge function are deliberately deferred, and that is what makes the deferral honest.** `claim_account_notice_deliveries` is the function that must read `auth.users.email` — a posture decision explicitly outside slice 1's scope. Slice 2 adds it as a straight copy of 0063's bodies. Keep all four states from day one so that slice adds no `ALTER`.

The `_audit_append` call stays: it is the record that the act *happened*. The owed row is a different thing — work that is **not yet done**. Do not try to drain the audit log: it has no `state`, no `attempt_count`, no claim, no way to record "already emailed" without mutating an append-only ledger, and its only indexes are `(click_id, created_at)` and `(actor_id)` with `click_id` NULL for every organisation event.

**The enqueue is gated on a lapse actually happening.** `withdraw_stream_sponsorship` on a self-paying parent matches zero entitlement rows (case F below) — that parent's access never changed, and emailing them "your sponsorship lapsed" would be a support ticket we manufactured. `_release_sponsored_receive` therefore reads `row_count` and enqueues only when it is greater than zero.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0108_organisation_sponsored_receive.test.sql`:

```sql
-- 0108_organisation_sponsored_receive.test.sql
--
-- Contract under test:
--   A. An org admin holding an unassigned STREAMING seat can sponsor a parent:
--      the parent's entitlement becomes active/school_sponsored, and the seat
--      is assigned to them.
--   B. A NON-ADMIN cannot sponsor. This is the cross-account write, so it is
--      the assertion that matters most.
--   C. An admin cannot sponsor using a PHOTOGRAPHER seat.
--   D. Precedence: sponsorship does NOT overwrite an existing own_subscription.
--   E. Withdrawal lapses a sponsored parent, frees the seat, and leaves exactly
--      ONE owed notice naming the organisation and the actor.
--   F. Withdrawal does NOT lapse a parent who has their own subscription, and
--      owes them NO notice.
--   G. ESCALATION: a sponsored parent holds a paid STREAMING seat. Admitted to a
--      Click, they must still be REFUSED capture. Without the product predicate
--      in _licence_applies_to_click this passes silently and R49 buys R99.
--   H. SEAT-RETURN via revoke_licence lapses the previous assignee.
--   I. SEAT-RETURN via transfer_licence lapses the OLD assignee.
--   J. SEAT-RETURN via assign_licence re-point lapses the OLD assignee.
--   K. The owed-notice outbox is deny-all and its enqueue helper is ungranted.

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
    v_other  uuid := gen_random_uuid();
    v_org    uuid;
    v_seat   uuid;
    v_seat2  uuid;
    v_seat3  uuid;
    v_seat4  uuid;
    v_seat5  uuid;
    v_photo  uuid;
    v_click  uuid;
    v_ctok   text;
    v_status public.stream_entitlement_status;
    v_source public.stream_entitlement_source;
    v_assg   uuid;
    v_actor  uuid;
    v_licref uuid;
    v_n      int;
    v_raised boolean;
begin
    insert into auth.users (id, email) values
        (v_admin, 'sp-admin@test.local'), (v_par, 'sp-parent@test.local'),
        (v_payer, 'sp-payer@test.local'), (v_other, 'sp-other@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('sp-admin@test.local');
    perform pg_temp.become(v_par);   perform public.create_account('sp-parent@test.local');
    perform pg_temp.become(v_payer); perform public.create_account('sp-payer@test.local');
    perform pg_temp.become(v_other); perform public.create_account('sp-other@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    perform public.sync_organisation_subscription(v_org, 'web-sponsor-001', 1, 5, 'org', null);

    select l.id into v_seat from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;

    -- Guard against a VACUOUS case B. An exception handler cannot tell "denied"
    -- from "function does not exist", so B would pass in the red phase for the
    -- wrong reason. Assert the function is actually there first.
    assert to_regprocedure('public.sponsor_stream_seat(uuid, uuid)') is not null,
        'B: sponsor_stream_seat is missing; case B would pass vacuously';

    -- B: a non-admin must not be able to do this.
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

    -- G. ESCALATION. The parent holds a paid STREAMING seat (case A). Put them in
    --    a SCHOOL Click so the free_personal arm cannot mask the result, and
    --    assert accept_capture REFUSES. Before the product predicate landed in
    --    _licence_applies_to_click this succeeded: kind='paid' was the whole test.
    perform pg_temp.become(v_admin);
    v_click := public.create_click(encode('greenfield-3b'::bytea, 'base64'), 'school');
    v_ctok  := public.create_invite(v_click, now() + interval '1 day', null);
    perform pg_temp.become(v_par);
    perform public.join_click(v_ctok);
    v_raised := false;
    begin
        perform public.accept_capture(v_click);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'G: a sponsored parent self-granted capture from a streaming seat';
    assert not exists (select 1 from public.membership m
                        where m.click_id = v_click and m.account_id = v_par and m.can_capture),
        'G: can_capture was set despite the raise';

    -- E. Withdrawal lapses the sponsored parent, frees the seat, owes ONE notice.
    perform pg_temp.become(v_admin);
    perform public.withdraw_stream_sponsorship(v_seat);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'lapsed', 'E: withdrawal did not lapse the sponsored parent';
    assert not public._stream_entitlement_admits(v_par),
        'E: the delivery gate still admits a lapsed parent';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat;
    assert v_assg is null, 'E: seat not returned to the pool';

    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_n = 1, 'E: expected exactly one owed notice, got ' || v_n;
    select d.actor_account_id, d.licence_id into v_actor, v_licref
      from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_actor = v_admin, 'E: the owed notice does not name who did it';
    assert v_licref = v_seat, 'E: the owed notice does not name the seat';
    assert exists (select 1 from public.account_notice_delivery d
                    where d.target_account_id = v_par
                      and d.kind = 'sponsorship-withdrawn'
                      and d.channel = 'email'
                      and d.organisation_id = v_org),
        'E: the owed notice is not routed to email for this organisation';

    -- E2. A second withdrawal on the same, now-unassigned seat is a no-op and
    --     owes nothing further.
    perform public.withdraw_stream_sponsorship(v_seat);
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_n = 1, 'E2: an idempotent re-withdrawal owed a second notice, count = ' || v_n;

    -- F. Withdrawal leaves a self-paying account alone, and owes it NOTHING.
    perform public.withdraw_stream_sponsorship(v_seat2);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_payer;
    assert v_status = 'active' and v_source = 'own_subscription',
        'F: withdrawal lapsed an account that pays for itself';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_payer;
    assert v_n = 0, 'F: a self-paying account was told its sponsorship lapsed';

    -- H. SEAT RETURN via revoke_licence. Re-sponsor onto a fresh seat, then
    --    revoke it as a plain seat operation. The entitlement must follow.
    select l.id into v_seat3 from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;
    perform public.sponsor_stream_seat(v_seat3, v_par);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active', 'H: re-sponsorship did not reactivate the parent';

    perform public.revoke_licence(v_seat3);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'lapsed', 'H: revoke_licence left the previous assignee entitled';
    -- One live notice per (account, organisation): the re-arm updates, never duplicates.
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_n = 1, 'H: the owed notice duplicated instead of re-arming, count = ' || v_n;
    select d.licence_id into v_licref from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_licref = v_seat3, 'H: the re-armed notice still names the old seat';

    -- I. SEAT RETURN via transfer_licence. The OLD assignee must lapse.
    select l.id into v_seat4 from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;
    perform public.sponsor_stream_seat(v_seat4, v_par);
    perform public.transfer_licence(v_seat4, v_other);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'lapsed', 'I: transfer_licence left the OLD assignee entitled';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat4;
    assert v_assg = v_other, 'I: transfer did not re-point the seat';

    -- J. SEAT RETURN via assign_licence re-point — the fourth path, same helper.
    select l.id into v_seat5 from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;
    perform public.sponsor_stream_seat(v_seat5, v_par);
    perform public.assign_licence(v_seat5, v_other);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'lapsed', 'J: assign_licence re-point left the OLD assignee entitled';

    -- K. The outbox is deny-all and its enqueue helper is granted to nobody.
    assert not has_table_privilege('authenticated', 'public.account_notice_delivery', 'SELECT'),
        'K: authenticated can select account_notice_delivery directly';
    assert not has_function_privilege('authenticated',
             'public._enqueue_account_notice(uuid, text, text, uuid, uuid, uuid)', 'EXECUTE'),
        'K: authenticated can call _enqueue_account_notice';
    assert not has_function_privilege('authenticated',
             'public._release_sponsored_receive(uuid, uuid)', 'EXECUTE'),
        'K: authenticated can call _release_sponsored_receive';

    raise notice '0108 organisation sponsored receive: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0108_organisation_sponsored_receive.test.sql
```
Expected: FAIL with `assertion failed - B: sponsor_stream_seat is missing; case B would pass vacuously`, and a non-zero exit. That guard exists precisely so the red phase cannot be satisfied by case B's exception handler swallowing a missing-function error.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0108_organisation_sponsored_receive.sql`:

```sql
-- 0108_organisation_sponsored_receive.sql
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

-- ---------------------------------------------------------------------------
-- account_notice_delivery — the owed-notice outbox.
--
-- Founder decision, 2026-07-27: a sponsorship lapse is SILENT in-app (no
-- interactive prompt) but the parent must still be TOLD, by email, what happened
-- and who did it. Slice 1 has no email provider, so slice 1 records the owed row
-- and slice 2's delivery drains it. No SMTP is invented here, and the
-- requirement is not dropped.
--
-- Faithful copy of the existing outbox idiom (approval_notification_delivery,
-- 0063; stream_notification_delivery, 0065): the same seven lifecycle columns,
-- the same four states, the same three indexes, the same on-conflict re-arm.
-- Three deliberate differences:
--   1. ACCOUNT-KEYED, not device-keyed. Both existing outboxes have
--      push_token_id NOT NULL, so an account with no registered device gets ZERO
--      owed rows. The parent whose sponsorship lapsed is exactly the person who
--      may have no device — which is why the channel is email.
--   2. A channel column, checked at exactly ('email'). Widening it later is a
--      one-line constraint swap; claiming channels we cannot send is dishonest.
--   3. NO email address, ever. auth.users is the only holder of an address
--      (0072 / 0081); the address is resolved at claim time, which is slice 2.
--
-- All four states ship now so slice 2 adds no ALTER. claim_* / mark_* and the
-- edge function are deliberately absent: they are the surface that must read
-- auth.users.email, and that is a posture decision outside slice 1's scope.
-- ---------------------------------------------------------------------------
create table if not exists public.account_notice_delivery (
    id                uuid primary key default gen_random_uuid(),
    target_account_id uuid not null references public.account (id) on delete cascade,
    channel           text not null default 'email',
    kind              text not null,
    organisation_id   uuid references public.organisation (id) on delete cascade,
    licence_id        uuid references public.licence (id) on delete set null,
    -- Who did it. The founder decision requires the notice to say so.
    actor_account_id  uuid references public.account (id) on delete set null,
    occurred_at       timestamptz not null default now(),
    state             text not null default 'pending',
    attempt_count     integer not null default 0,
    available_at      timestamptz not null default now(),
    locked_at         timestamptz,
    sent_at           timestamptz,
    last_error        text,
    created_at        timestamptz not null default now(),
    updated_at        timestamptz not null default now(),
    constraint account_notice_delivery_channel_check check (channel in ('email')),
    constraint account_notice_delivery_kind_check    check (kind in ('sponsorship-withdrawn')),
    constraint account_notice_delivery_state_check
        check (state in ('pending', 'sending', 'sent', 'failed'))
);

alter table public.account_notice_delivery enable row level security;
revoke all on public.account_notice_delivery from anon, authenticated;

create index if not exists account_notice_delivery_pending_idx
    on public.account_notice_delivery (state, available_at, created_at)
    where state = 'pending';

create index if not exists account_notice_delivery_target_idx
    on public.account_notice_delivery (target_account_id);

-- One live notice per account per channel per kind per organisation; sent and
-- failed history is retained. The coalesce is the 0063 idiom and is load-bearing:
-- organisation_id is nullable, and under Postgres' default NULLS DISTINCT two
-- NULL rows would not conflict, so the ON CONFLICT re-arm would silently stop
-- firing and every lapse would write another row.
create unique index if not exists account_notice_delivery_live_unique
    on public.account_notice_delivery (
        target_account_id,
        channel,
        kind,
        coalesce(organisation_id, '00000000-0000-0000-0000-000000000000'::uuid)
    )
    where state in ('pending', 'sending');

comment on table public.account_notice_delivery is
    'ADR-0055 — durable owed-notice outbox for account-addressed notices that are not push. Written in slice 1, drained by slice 2''s email delivery. Account-keyed (not device-keyed) and holds NO email address: auth.users is the only holder and the address is resolved at claim time. Deny-all: RLS on, no policies, no grants.';
```

- [ ] **Step 4: Write _enqueue_account_notice**

Create `supabase/schema/functions/_enqueue_account_notice.sql`:

```sql
-- public._enqueue_account_notice
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _enqueue_account_notice(account, kind, channel, organisation, licence, actor)
--   -> rows written
--
-- Records that a notice is OWED to an account. Slice 2's delivery drains it.
-- Body copied from _enqueue_approval_notification_for_account: the same
-- allow-list validation, the same ON CONFLICT re-arm against the live-unique
-- key, the same row_count return.
--
-- RE-ARM, NOT DUPLICATE. A parent whose sponsorship lapses, is re-sponsored and
-- lapses again gets ONE email describing the most recent lapse — so the update
-- refreshes occurred_at, the actor and the seat, and clears any prior error.
-- Because the unique index is partial on ('pending','sending'), sent and failed
-- history is retained and never blocks a genuinely new later notice.
--
-- NEVER STORES AN ADDRESS. The row keys on target_account_id; auth.users is the
-- only holder of an email address, and resolving it is the deferred claim RPC's
-- job (see 0072 / 0081 for the posture this preserves).
--
-- Internal: revoked from every client role, granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._enqueue_account_notice(
    p_account_id       uuid,
    p_kind             text,
    p_channel          text default 'email',
    p_organisation_id  uuid default null,
    p_licence_id       uuid default null,
    p_actor_account_id uuid default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count integer := 0;
begin
    if p_account_id is null then
        return 0;
    end if;
    if p_kind not in ('sponsorship-withdrawn') then
        raise exception '_enqueue_account_notice: unsupported kind %', p_kind;
    end if;
    if coalesce(p_channel, 'email') not in ('email') then
        raise exception '_enqueue_account_notice: unsupported channel %', p_channel;
    end if;

    insert into public.account_notice_delivery (
        target_account_id,
        channel,
        kind,
        organisation_id,
        licence_id,
        actor_account_id,
        occurred_at
    )
    values (
        p_account_id,
        coalesce(p_channel, 'email'),
        p_kind,
        p_organisation_id,
        p_licence_id,
        p_actor_account_id,
        now()
    )
    on conflict (target_account_id, channel, kind,
                 coalesce(organisation_id, '00000000-0000-0000-0000-000000000000'::uuid))
        where state in ('pending', 'sending')
    do update set
        occurred_at      = excluded.occurred_at,
        licence_id       = excluded.licence_id,
        actor_account_id = excluded.actor_account_id,
        available_at     = now(),
        updated_at       = now(),
        last_error       = null;

    get diagnostics v_count = row_count;
    return v_count;
end;
$$;

comment on function public._enqueue_account_notice(uuid, text, text, uuid, uuid, uuid) is
    'ADR-0055 — internal helper: records that a notice is OWED to an account, for slice 2''s email delivery to drain. Re-arms an existing live row rather than duplicating. Keys on target_account_id and NEVER stores an email address.';

revoke execute on function public._enqueue_account_notice(uuid, text, text, uuid, uuid, uuid) from public, anon, authenticated;
```

- [ ] **Step 5: Write _release_sponsored_receive**

Create `supabase/schema/functions/_release_sponsored_receive.sql`:

```sql
-- public._release_sponsored_receive
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _release_sponsored_receive(licence_id, previous_assignee) -> entitlements lapsed
--
-- THE ONE PLACE THE ENTITLEMENT FOLLOWS THE SEAT. Every path that frees or
-- re-points a seat calls this: withdraw_stream_sponsorship, revoke_licence,
-- transfer_licence and assign_licence. Before it existed, none of them touched
-- stream_entitlement, there is no trigger on public.licence, and
-- _stream_entitlement_admits gates on status alone — so revoke-then-re-sponsor
-- let ONE billed seat back an unlimited number of live entitlements, and a
-- transfer left the old assignee entitled.
--
-- READS THE PRODUCT ITSELF, and does nothing for a photographer seat. A staffer
-- may hold BOTH a photographer seat and a sponsored streaming seat; releasing
-- the photographer seat must not lapse a receive entitlement that a different
-- seat is funding.
--
-- DOES NOTHING IF ANOTHER SEAT FROM THE SAME ORGANISATION STILL FUNDS THEM.
-- Two streaming seats from one organisation on one account should not happen,
-- but if it does, releasing one must not lapse an entitlement the other pays for.
--
-- THE NOTICE IS GATED ON AN ACTUAL LAPSE. row_count > 0 is the test. A
-- self-paying parent matches zero rows — their access never changed, and telling
-- them their sponsorship lapsed would be a support ticket we manufactured.
--
-- Internal: revoked from every client role, granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._release_sponsored_receive(
    p_licence_id        uuid,
    p_previous_assignee uuid
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org     uuid;
    v_product public.licence_product;
    v_lapsed  integer := 0;
begin
    if p_licence_id is null or p_previous_assignee is null then
        return 0;
    end if;

    select l.organisation_id, l.product
      into v_org, v_product
      from public.licence l where l.id = p_licence_id;

    -- A personal seat funds no sponsorship; a photographer seat funds no receive
    -- entitlement. Either way there is nothing riding on this seat.
    if v_org is null or v_product is distinct from 'streaming' then
        return 0;
    end if;

    if exists (
        select 1 from public.licence l2
         where l2.organisation_id = v_org
           and l2.product = 'streaming'
           and l2.assignee_id = p_previous_assignee
           and l2.id <> p_licence_id
    ) then
        return 0;   -- another seat from the same organisation still funds them
    end if;

    update public.stream_entitlement e
       set status                     = 'lapsed',
           sponsoring_organisation_id = null,
           updated_at                 = now()
     where e.account_id = p_previous_assignee
       and e.source = 'school_sponsored'
       and e.sponsoring_organisation_id = v_org;
    get diagnostics v_lapsed = row_count;

    if v_lapsed > 0 then
        -- Founder decision, 2026-07-27: silent in-app, but a notice is owed.
        perform public._enqueue_account_notice(
            p_previous_assignee,
            'sponsorship-withdrawn',
            'email',
            v_org,
            p_licence_id,
            auth.uid()
        );
    end if;

    return v_lapsed;
end;
$$;

comment on function public._release_sponsored_receive(uuid, uuid) is
    'ADR-0055 — internal helper: the single place a sponsored receive entitlement follows its seat. Called by withdraw_stream_sponsorship, revoke_licence, transfer_licence and assign_licence. Lapses the previous assignee and enqueues the owed email notice, but only when a row actually lapsed.';

revoke execute on function public._release_sponsored_receive(uuid, uuid) from public, anon, authenticated;
```

- [ ] **Step 6: Write sponsor_stream_seat**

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

- [ ] **Step 7: Write withdraw_stream_sponsorship**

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
--
-- The lapse itself is delegated to _release_sponsored_receive, which is also
-- what revoke_licence, transfer_licence and assign_licence call. There is
-- exactly one implementation of "the entitlement follows the seat", so no path
-- can drift from the others. The lapse is SILENT in-app; the helper enqueues the
-- owed email notice (founder decision, 2026-07-27).
--
-- The audit append fires whether or not anything lapsed — it records the ACT.
-- The owed notice does not: it is gated inside the helper on a row actually
-- having lapsed, so a self-paying parent is never told otherwise.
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
    if v_product <> 'streaming' then
        raise exception 'withdraw_stream_sponsorship: seat % is a % seat, not a streaming seat', p_licence_id, v_product;
    end if;

    update public.licence set assignee_id = null where id = p_licence_id;

    if v_assignee is null then
        return;  -- idempotent
    end if;

    perform public._release_sponsored_receive(p_licence_id, v_assignee);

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

- [ ] **Step 8: Rebuild revoke_licence, transfer_licence and assign_licence**

All three are canonical files defined exactly once, in `0010_licences_billing.sql`, and never revised — so that is the true-latest base for each. Keep each file's existing ADR-0050 header block and replace the function body. The **only** change in each is capturing the previous assignee and calling the shared helper; the gate, the existence check, the signature and the EXECUTE posture are untouched.

`supabase/schema/functions/revoke_licence.sql`:

```sql
-- ---------------------------------------------------------------------------
-- revoke_licence(licence_id)
--   Revokes a seat (§7.8). Owner-gated. Unassigns (assignee_id := null). The
--   seat remains owned and re-assignable. Idempotent.
--
--   ADR-0055: a seat can now fund a RECEIVE ENTITLEMENT, so freeing it must free
--   that too. Without this, revoke-then-re-sponsor lets ONE billed seat back an
--   unlimited number of live entitlements — there is no trigger on public.licence
--   and _stream_entitlement_admits gates on status alone. The helper is a no-op
--   for a personal seat or a photographer seat, so nothing else changes.
-- ---------------------------------------------------------------------------
create or replace function public.revoke_licence(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_previous uuid;
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'revoke_licence: caller does not own licence %', p_licence_id;
    end if;

    select l.assignee_id into v_previous from public.licence l where l.id = p_licence_id;

    update public.licence set assignee_id = null where id = p_licence_id;

    perform public._release_sponsored_receive(p_licence_id, v_previous);
end;
$$;

comment on function public.revoke_licence(uuid) is
    'data-model.md §7.8 / ADR-0055 — revokes (unassigns) a licence seat (is_licence_owner-gated; idempotent). A sponsored receive entitlement riding on the seat is released with it.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.revoke_licence(uuid)           from public, anon;
grant execute on function public.revoke_licence(uuid)            to authenticated;
```

`supabase/schema/functions/transfer_licence.sql`:

```sql
-- ---------------------------------------------------------------------------
-- transfer_licence(licence_id, new_assignee)
--   Re-assigns a seat (§7.8). Owner-gated. Re-points assignee_id. The new
--   assignee must exist. Idempotent.
--
--   ADR-0055: releases the OLD assignee's sponsored receive entitlement. Without
--   this, a transfer leaves the previous holder entitled AND makes the new one
--   entitled — one seat, two live entitlements. The `is distinct from` guard
--   means re-transferring to the same account stays a true no-op and does not
--   lapse somebody who still holds the seat.
-- ---------------------------------------------------------------------------
create or replace function public.transfer_licence(
    p_licence_id   uuid,
    p_new_assignee uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_previous uuid;
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'transfer_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_new_assignee and a.closed_at is null) then
        raise exception 'transfer_licence: new assignee account % does not exist', p_new_assignee;
    end if;

    select l.assignee_id into v_previous from public.licence l where l.id = p_licence_id;

    update public.licence set assignee_id = p_new_assignee where id = p_licence_id;

    if v_previous is distinct from p_new_assignee then
        perform public._release_sponsored_receive(p_licence_id, v_previous);
    end if;
end;
$$;

comment on function public.transfer_licence(uuid, uuid) is
    'data-model.md §7.8 / ADR-0055 — re-assigns a licence seat to a new account (is_licence_owner-gated). The previous assignee''s sponsored receive entitlement is released with the seat.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.transfer_licence(uuid, uuid)   from public, anon;
grant execute on function public.transfer_licence(uuid, uuid)    to authenticated;
```

`supabase/schema/functions/assign_licence.sql`:

```sql
-- ---------------------------------------------------------------------------
-- assign_licence(licence_id, assignee_account_id)
--   Assigns a seat (§7.8; usually bundled into propose_capture's offer).
--   Owner-gated. Sets assignee_id. Idempotent. The two-sided accept half is
--   accept_licence. The target account must exist.
--
--   ADR-0055: assigning OVER an existing assignee is the same hole as
--   transfer_licence — the fourth unassign path, closed by the same helper.
--   Assigning an unassigned seat is unaffected: v_previous is null and the
--   helper returns 0 immediately.
-- ---------------------------------------------------------------------------
create or replace function public.assign_licence(
    p_licence_id          uuid,
    p_assignee_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_previous uuid;
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'assign_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_assignee_account_id and a.closed_at is null) then
        raise exception 'assign_licence: assignee account % does not exist', p_assignee_account_id;
    end if;

    select l.assignee_id into v_previous from public.licence l where l.id = p_licence_id;

    update public.licence set assignee_id = p_assignee_account_id where id = p_licence_id;

    if v_previous is distinct from p_assignee_account_id then
        perform public._release_sponsored_receive(p_licence_id, v_previous);
    end if;
end;
$$;

comment on function public.assign_licence(uuid, uuid) is
    'data-model.md §7.8 / ADR-0055 — assigns a licence seat to an account (is_licence_owner-gated). Re-pointing an already-assigned seat releases the previous assignee''s sponsored receive entitlement.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.assign_licence(uuid, uuid)     from public, anon;
grant execute on function public.assign_licence(uuid, uuid)      to authenticated;
```

- [ ] **Step 9: Register the new function files in `supabase/config.toml`**

Four new files, all `language plpgsql`: `_enqueue_account_notice.sql`, `_release_sponsored_receive.sql`, `sponsor_stream_seat.sql`, `withdraw_stream_sponsorship.sql`. `assign_licence.sql`, `revoke_licence.sql` and `transfer_licence.sql` are already listed — they were edited in place.

Every caller here is `plpgsql` and resolves references at runtime, so nothing in this task imposes an ordering constraint. Confirm with the sync check rather than by inspection:

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`.

- [ ] **Step 10: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

for m in 0104_organisation_foundation 0105_organisation_invitation \
         0106_organisation_owned_seats 0107_organisation_flow_pool \
         0108_organisation_sponsored_receive; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "supabase/migrations/${m}.sql"
done
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0108_organisation_sponsored_receive.test.sql
```
Expected: PASS, ending with `NOTICE: 0108 organisation sponsored receive: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 11: Run the licence and streaming regression tests**

Rebuilding three functions that every seat operation goes through earns its own check, separate from the full sweep in Task 7.

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

fail=0
for t in supabase/tests/0096_stream_subscription_owner_immutable.test.sql \
         supabase/tests/0106_organisation_owned_seats.test.sql; do
  echo "--- $t"
  out="$(psql "$DB_URL" -v ON_ERROR_STOP=1 -f "$t" 2>&1)" \
    || { echo "FAILED: $t"; echo "$out" | tail -20; fail=1; }
done
[ "$fail" -eq 0 ] || { echo "REGRESSION FAILED"; exit 1; }
echo "REGRESSION GREEN"
```
Expected: `REGRESSION GREEN`. Task 3's seat test exercises `assign_licence` and `accept_licence` on unassigned seats, which is exactly the path the rebuild must leave alone.

- [ ] **Step 12: Commit**

```bash
git add supabase/config.toml supabase/migrations/0108_organisation_sponsored_receive.sql supabase/schema/functions/_enqueue_account_notice.sql supabase/schema/functions/_release_sponsored_receive.sql supabase/schema/functions/sponsor_stream_seat.sql supabase/schema/functions/withdraw_stream_sponsorship.sql supabase/schema/functions/revoke_licence.sql supabase/schema/functions/transfer_licence.sql supabase/schema/functions/assign_licence.sql supabase/tests/0108_organisation_sponsored_receive.test.sql
git commit -m "feat(org): sponsored receive entitlement, seat-return release helper, and the owed-notice outbox"
```

---

### Task 6: Salesperson and the commission ledger

**Files:**
- Create: `supabase/migrations/0109_salesperson_and_commission.sql`
- Create: `supabase/schema/functions/set_salesperson.sql`
- Create: `supabase/schema/functions/assign_organisation_salesperson.sql`
- Create: `supabase/schema/functions/set_organisation_discount.sql`
- Create: `supabase/schema/functions/accrue_organisation_commission.sql`
- Test: `supabase/tests/0109_salesperson_and_commission.test.sql`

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

Create `supabase/tests/0109_salesperson_and_commission.test.sql`:

```sql
-- 0109_salesperson_and_commission.test.sql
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

    raise notice '0109 salesperson and commission: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0109_salesperson_and_commission.test.sql
```
Expected: FAIL at the FIRST assertion of case A with `ERROR: function "public.set_salesperson(uuid, numeric, boolean)" does not exist`, and a non-zero exit.

It is **not** `relation "public.commission_accrual" does not exist`, and the reason is worth knowing before you read the failure: `has_function_privilege` parses its second argument as a `regprocedure`, so a missing function makes it **raise** rather than return false. Case A therefore aborts the block before anything reaches the table. The same trap makes a `has_function_privilege` assertion useless as a "this is not granted" check when the function might legitimately be absent — here it is exactly what we want, because in the green phase the function must exist and must be ungranted.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0109_salesperson_and_commission.sql`:

```sql
-- 0109_salesperson_and_commission.sql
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

The organisation table from Task 1 does not yet carry the override. Append to `supabase/migrations/0109_salesperson_and_commission.sql`:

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

All four are `language plpgsql` and belong in the first group: `accrue_organisation_commission.sql`, `assign_organisation_salesperson.sql`, `set_organisation_discount.sql`, `set_salesperson.sql`. They are granted to nobody, which is an `EXECUTE` posture inside each file and nothing to do with this list; both apply paths apply them regardless.

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`.

- [ ] **Step 7: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

for m in 0104_organisation_foundation 0105_organisation_invitation \
         0106_organisation_owned_seats 0107_organisation_flow_pool \
         0108_organisation_sponsored_receive 0109_salesperson_and_commission; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "supabase/migrations/${m}.sql"
done
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0109_salesperson_and_commission.test.sql
```
Expected: PASS, ending with `NOTICE: 0109 salesperson and commission: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 8: Commit**

```bash
git add supabase/config.toml supabase/migrations/0109_salesperson_and_commission.sql supabase/schema/functions/set_salesperson.sql supabase/schema/functions/assign_organisation_salesperson.sql supabase/schema/functions/set_organisation_discount.sql supabase/schema/functions/accrue_organisation_commission.sql supabase/tests/0109_salesperson_and_commission.test.sql
git commit -m "feat(org): salesperson flag, operator discount, and the immutable commission ledger"
```

---

### Task 7: Full-suite regression and advisor check

**Files:**
- Test: every file in `supabase/tests/`

**Interfaces:**
- Consumes: everything from Tasks 1 to 6.
- Produces: no new code. This task is the gate that says slice 1 did not break the product it was added to.

Relaxing `owner_id` on two tables and rewriting `is_licence_owner`, `_licence_applies_to_click`, `_flow_debit`, `assign_licence`, `revoke_licence` and `transfer_licence` touches paths that existing features depend on — including the capture-licence rule and every seat operation in the product. That is the whole reason this is its own task with its own reviewer gate.

- [ ] **Step 1: Rebuild the database from zero and apply every migration cleanly**

Run the **cold rebuild** block from Global Constraints in full. It destroys the local volume, so warn first.

Expected: `Applied 105 migrations from zero.` (99 existing plus this slice's six) and `Applied 15N canonical function files (ADR-0050 apply-order).`, exit 0 — that is, migrations 0001 to 0109 apply with no error. If the migration count is not 105, a file is missing or an ordinal collided; stop and check `python3 scripts/check-migration-ordinals.py` before going further.

- [ ] **Step 2: Run every test in the suite, and fail loudly**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

fail=0
for f in supabase/tests/*.test.sql; do
  echo "--- $f"
  if ! out="$(psql "$DB_URL" -v ON_ERROR_STOP=1 -f "$f" 2>&1)"; then
    echo "FAILED: $f"
    echo "$out" | tail -20
    fail=1
  fi
done
if [ "$fail" -ne 0 ]; then
  echo "SUITE FAILED"
  exit 1
fi
echo "SUITE GREEN"
```
Expected: `SUITE GREEN` and exit 0 — 35 files (29 existing plus this slice's six).

`-v ON_ERROR_STOP=1` is what makes this loop mean anything. Without it, a failed `plpgsql` `assert` aborts the transaction but the trailing `rollback` succeeds, `psql` exits **0**, and the loop reports green while asserting nothing. Capturing output, echoing `FAILED:`, setting the flag and exiting non-zero is the second half: a loop that only prints a failure is invisible to CI.

- [ ] **Step 3: Assert every new function pins its search path and none is over-granted**

```bash
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -v ON_ERROR_STOP=1 -c "
select p.proname,
       p.proconfig,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated_can_execute
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and (p.proname like '%organisation%'
        or p.proname in ('sponsor_stream_seat','withdraw_stream_sponsorship',
                         'set_salesperson','_flow_pool_for_publisher','_flow_debit',
                         'is_licence_owner','_licence_applies_to_click',
                         '_enqueue_account_notice','_release_sponsored_receive',
                         'assign_licence','revoke_licence','transfer_licence'))
 order by p.proname;"
```
Expected: every row's `proconfig` contains a `search_path` entry (never NULL), and `authenticated_can_execute` is **false** for `set_salesperson`, `set_organisation_discount`, `assign_organisation_salesperson`, `accrue_organisation_commission`, `_flow_debit`, `_flow_pool_for_publisher`, `_licence_applies_to_click`, `_enqueue_account_notice` and `_release_sponsored_receive`. Any other row may be true.

The `0029_authenticated_security_definer_function_executable` advisor will keep firing on the new RPCs. That is the intended posture — deny-all tables plus `EXECUTE`-only `SECURITY DEFINER` functions — and is not a defect.

- [ ] **Step 4: Verify no function was changed by a migration, and every new file is registered**

```bash
grep -lE "create or replace function" supabase/migrations/010[4-9]_*.sql
```
Expected: no output. ADR-0050 requires every function change to live in `supabase/schema/functions/`.

```bash
python3 scripts/check-migration-ordinals.py
```
Expected: exit 0, with only the allowlisted `0065` pair reported. This slice's ordinals are 0104 to 0109 and none of them may collide.

```bash
for f in $(git diff --name-only origin/staging...HEAD -- supabase/schema/functions/); do
  b=$(basename "$f")
  grep -q "$b" supabase/config.toml || echo "UNREGISTERED: $b"
done
```
Expected: no line beginning with `UNREGISTERED:`. An unregistered function file is invisible to the CLI seed path and to the deploy.

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`. This is the stronger check of the two — `config.toml` and `apply-order` must stay byte-order-identical, because CI applies the function set through `apply-order` and the CLI applies it through `config.toml`.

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

Apply the five corrections from the top of this plan. Two of them are the ones most easily missed, so they are spelled out:

**§4.3 is stale in two separate ways and both are now false.** It says `assign_licence`, `accept_licence`, `revoke_licence` and `transfer_licence` "need no behavioural change", and it names `revoke_licence` as the seat-return path with the words "This is already the behaviour of `revoke_licence`". Neither survives Task 5. Three of those four functions were rebuilt to call `_release_sponsored_receive`, because a seat can now fund a receive entitlement and none of them touched `stream_entitlement`: there is no trigger on `public.licence` and `_stream_entitlement_admits` gates on `status` alone, so revoke-then-re-sponsor let one billed seat back unlimited live entitlements and a transfer left the old assignee entitled. Returning a seat to the pool is now *two* facts — the seat is unassigned **and** the entitlement riding on it is released — and the second one is new code.

**§4.5 must state the lapse behaviour the founder decided.** The lapse is silent in-app — no interactive prompt — but a notice is owed to the parent by email, naming the organisation and who did it. Slice 1 writes the owed row into `public.account_notice_delivery`; slice 2 adds the delivery. Say that plainly rather than leaving "they lapse after a grace window, with copy that says so honestly", which implies an in-app surface that does not exist.

Then the rest: in `docs/organisation-portal-slice-1-design.md` §4.5, replace the claim that a new `org_sponsored` source value is added with the fact that `school_sponsored` already exists and only a `sponsoring_organisation_id` column is new. In §6, replace the claim that the delivery gate changes with the fact that `_flow_debit` is the seam and `fetch_stream_blob_ciphertext` is untouched. In §10, remove the delivery-gate risk and keep the sponsorship-write risk.

The design document in this repo was already rewritten for §4.2, §4.3, §4.5, §5, §8 and §11 when this plan was revised on 2026-07-27. Confirm those sections still match what shipped, and carry **every** correction above into ADR-0055, which still has the old wording in its status paragraph and §2.3 — it was written before the founder decisions and before the seat-return hole was found.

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
