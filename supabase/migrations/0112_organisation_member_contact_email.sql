-- 0112_organisation_member_contact_email.sql
--
-- ADR-0057 — THE ADDRESS AN ORGANISATION HAS ON RECORD FOR ONE OF ITS MEMBERS.
--
-- ===========================================================================
-- POSTURE-CRACKING. Read ADR-0057 before touching this.
-- ===========================================================================
-- This is the first ACCOUNT HOLDER's contact address to enter the app schema. It
-- falsifies an unqualified sentence carried in ADR-0046 §2.3/§3/§5, ADR-0056
-- §2.2/§3/§5, and docs/legal/DPIA-note-818-admin-verified-emails.md §9/§12 —
-- "no contact PII is stored in the app schema ... no column, no table, no
-- roster". Those amendments ship WITH this migration (CLAUDE.md: the triggering
-- feature ships its own protocol updates). It must not land without them.
--
-- BE PRECISE, OR BE CAUGHT. The line was never clean: organisation.billing_email
-- has been `text not null` since 0104. What changes here is the narrower and more
-- important claim — that no NATURAL PERSON's contact address is stored. Do not
-- let the ADR present this as the first contact address in the schema; a reviewer
-- finds billing_email in ninety seconds. The honest distinction is the one
-- ADR-0055 already leans on: billing_email is a business address on a commercial
-- record, this is a person's.
--
-- WHY A STORED VALUE, NOT A LOOKUP (founder decision, 2026-08-06/08). A live read
-- shows whatever the account holds right now and would silently follow an address
-- change this Organisation was never given. A stored value is a historical fact
-- about ONE relationship. It carries a date, a provenance, and an end.
--
-- Nothing in the shipped client can change an account's address today (no
-- email-change RPC exists, and no call site reaches GoTrue's updateUser), so
-- drift is a FUTURE risk rather than a demonstrated one. The decision rests on
-- the historical-fact framing, which stands on its own. Do not overstate it.
--
-- WHY THE BACKFILL IS HERE AND THE HELPER IS NOT. CI and the staging deploy both
-- apply migrations FIRST and supabase/schema/functions SECOND
-- (.github/workflows/supabase-sql-tests.yml, "Apply canonical schema/functions
-- (ADR-0050)"; supabase/schema/README.md "How these get applied"). So this file
-- cannot call public._organisation_contact_email — it does not exist yet at apply
-- time. The backfill inlines the same predicate, which is also the correct split:
-- a one-shot repair of existing rows is a historical event and migrations own it.
--
-- SAME REASON THE RATCHET FUNCTION IS DEFINED HERE. CREATE TRIGGER resolves its
-- function to an OID at creation time. A trigger binding in a migration pointing
-- at a canonical-file-only function raises "function does not exist" on apply.
-- 0078_click_purpose_set.sql:95-117 is the precedent: function inline, then the
-- trigger. The canonical file carries the identical body from then on.
--
-- WHAT IS DELIBERATELY ABSENT: no index on contact_email (an index is a "which
-- Organisations hold this address?" surface and nothing asks that; the primary
-- key already covers the only access path), and no unique constraint (two members
-- of one Organisation may share a household address).
--
-- Additive and idempotent throughout: a re-apply is a no-op.

-- ===========================================================================
-- (1) PROVENANCE. Two values, and the distinction is load-bearing.
-- ===========================================================================
do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'organisation_contact_provenance'
                    and t.typnamespace = 'public'::regnamespace) then
    -- 'snapshot'  — the address this account held when the Organisation recorded
    --               it. Proves NOTHING about the person's intent toward this
    --               Organisation: joining is by BEARER CODE (0105 — the
    --               invitation names nobody), so the address was never part of
    --               forming the relationship and this value went and fetched one
    --               after the fact.
    -- 'confirmed' — the person proved control by redeeming an invitation
    --               ADDRESSED to it (register §6.1). NOTHING WRITES THIS YET. It
    --               ships now so invite-by-email is one `case` expression rather
    --               than a migration.
    --
    -- BOTH ARE GoTrue-CONFIRMED ADDRESSES. The rule in
    -- _organisation_contact_email refuses an unconfirmed one at every write. So
    -- the difference is NOT verified-vs-unverified; it is who verified it for
    -- whom. The console copy must not blur that.
    create type public.organisation_contact_provenance as enum ('snapshot', 'confirmed');
  end if;
end $$;

-- ===========================================================================
-- (2) THE COLUMNS.
-- ===========================================================================
alter table public.organisation_membership
    add column if not exists contact_email              text,
    add column if not exists contact_email_provenance   public.organisation_contact_provenance,
    add column if not exists contact_email_recorded_at  timestamptz,
    add column if not exists contact_email_forgotten_at timestamptz;

comment on column public.organisation_membership.contact_email is
    'ADR-0057 — the address this Organisation has on record for this member. A SNAPSHOT, never a live resolution: it is a historical fact about THIS relationship and deliberately does not follow a later change to the account. Only ever an address auth.users had CONFIRMED (ADR-0046 §2.2''s rule, applied to a write). Normalised to lower(btrim(...)) and held to that by organisation_membership_contact_email_shape. NULL is an ordinary, permanent state, not a pending one.';
comment on column public.organisation_membership.contact_email_provenance is
    'ADR-0057 — how the address got here. ''snapshot'': read off the account; nobody proved anything to this Organisation. ''confirmed'': the person proved control by redeeming an invitation addressed to it. Both are GoTrue-confirmed addresses — the difference is who verified it for whom. NEVER a gate: nothing refuses an action because a provenance is ''snapshot'', or the backfilled seven become second-class members for a reason nobody decided.';
comment on column public.organisation_membership.contact_email_recorded_at is
    'ADR-0057 — when the Organisation obtained the address. NOT joined_at: the 0112 backfill recorded seven addresses months after those members joined, and after 0112 those two stamps differ on every existing row. This is where a retention period starts counting and how an admin judges whether a snapshot is stale. A RECORD, never a comparison operand.';
comment on column public.organisation_membership.contact_email_forgotten_at is
    'ADR-0057 — the MEMBER''s own objection. Set ONLY by their own acts: forget_my_organisation_email and close_account. Deliberately NOT set by remove_organisation_member (the Organisation''s housekeeping, which leaves the door open). While it stands no Organisation-side writer may record an address; the member''s own record_my_organisation_email is the only thing that clears it. That asymmetry is the whole meaning of the column: the stamp belongs to the data subject and to nobody else.';

-- ===========================================================================
-- (3) THE CONSTRAINTS. Each makes a wrong write impossible, not merely unlikely.
-- ===========================================================================
do $$
begin
  -- All three or none. An address with no provenance and no date is not a record,
  -- it is a rumour. This is also what makes the console's rendering TOTAL: two
  -- states, never a half-state to invent copy for.
  if not exists (select 1 from pg_constraint
                  where conname  = 'organisation_membership_contact_email_triple'
                    and conrelid = 'public.organisation_membership'::regclass) then
    alter table public.organisation_membership
      add constraint organisation_membership_contact_email_triple check (
            (contact_email is null) = (contact_email_provenance  is null)
        and (contact_email is null) = (contact_email_recorded_at is null)
      );
  end if;

  -- THE auth_ref TRAP, CLOSED. public.account.auth_ref is `text not null` holding
  -- whatever the client passed to create_account, and on staging 2 of 5 accounts
  -- hold their own account UUID there (written by ios/streaming-ui-staging-demo.sql)
  -- while auth.users holds a genuine address for those same accounts. That is what
  -- an unvalidated text column collects. A UUID has no '@'.
  --
  -- Normalisation is enforced HERE, not only in the writer, so a caller that
  -- bypasses the helper fails loud rather than storing a second spelling of one
  -- address — get_account_id_by_email matches case-insensitively, so an
  -- un-normalised value would not round-trip against the exact reverse lookup the
  -- addressed invitation needs. There is no citext on staging (verified), so this
  -- is a CHECK rather than a type.
  --
  -- Deliberately NOT RFC 5322: the only job is to refuse a value that could never
  -- be an address. A stricter pattern would refuse a deliverable one and abort the
  -- transaction that was recording it.
  if not exists (select 1 from pg_constraint
                  where conname  = 'organisation_membership_contact_email_shape'
                    and conrelid = 'public.organisation_membership'::regclass) then
    alter table public.organisation_membership
      add constraint organisation_membership_contact_email_shape check (
        contact_email is null
        or (contact_email = lower(btrim(contact_email))
            and contact_email ~ '^[^[:space:]@]+@[^[:space:]@]+$'
            and length(contact_email) <= 320)
      );
  end if;

  -- An address and a standing objection are mutually exclusive. Recording while a
  -- stamp stands therefore REQUIRES clearing the stamp in the same statement, and
  -- `contact_email_forgotten_at = null` is greppable: exactly one function in the
  -- repo may contain it, and it is the member's own.
  if not exists (select 1 from pg_constraint
                  where conname  = 'organisation_membership_contact_email_not_while_forgotten'
                    and conrelid = 'public.organisation_membership'::regclass) then
    alter table public.organisation_membership
      add constraint organisation_membership_contact_email_not_while_forgotten check (
        contact_email is null or contact_email_forgotten_at is null
      );
  end if;
end $$;

-- ===========================================================================
-- (4) THE RATCHET. Write-once lives on the TABLE, not inside a function, so the
--     next function somebody writes inherits it without reading anything.
--
--     Function body defined HERE (0078 precedent) because the trigger binding is
--     a migration object and CREATE TRIGGER resolves the function at creation.
--     supabase/schema/functions/organisation_membership_contact_email_ratchet.sql
--     carries the identical body from now on; this copy becomes inert history.
--
--     UPDATE only. The three CHECKs above govern INSERT, and there is no prior
--     state to ratchet against on a row that did not exist.
-- ===========================================================================
create or replace function public.organisation_membership_contact_email_ratchet()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if new.contact_email              is not distinct from old.contact_email
   and new.contact_email_provenance   is not distinct from old.contact_email_provenance
   and new.contact_email_recorded_at  is not distinct from old.contact_email_recorded_at
   and new.contact_email_forgotten_at is not distinct from old.contact_email_forgotten_at then
        return new;                              -- not our business
    end if;

    -- ERASURE IS NEVER REFUSED. close_account, remove_organisation_member and
    -- forget_my_organisation_email all travel this branch and none of them may
    -- ever be blocked by a rule about writes.
    if new.contact_email is null then
        -- ...but an erasure may not quietly withdraw the member's objection. Only
        -- a statement that RECORDS an address may clear the stamp, and only the
        -- member's own RPC does that.
        if old.contact_email_forgotten_at is not null
           and new.contact_email_forgotten_at is null then
            raise exception 'organisation_membership: contact_email_forgotten_at records the member''s own objection; it is cleared only by recording an address, never by an erasure'
                using errcode = 'insufficient_privilege';
        end if;
        return new;
    end if;

    -- A CONFIRMED address is not downgradable by one read off the account. This
    -- closes a real attack: wait for the member's auth address to change, record,
    -- and the Organisation now holds an address the member never gave it, sitting
    -- where a proved one used to be.
    if old.contact_email_provenance = 'confirmed'
       and new.contact_email_provenance = 'snapshot' then
        raise exception 'organisation_membership: a CONFIRMED address is not overwritable by one read off the account'
            using errcode = 'insufficient_privilege';
    end if;

    -- WRITE-ONCE. Erase and record again; never edit in place. An in-place edit
    -- produces a row whose recorded_at says one thing and whose value came from
    -- somewhere else. Forcing the erase makes the intermediate state real, and it
    -- means every non-null value in this column has a single dated origin.
    if old.contact_email is not null
       and old.contact_email is distinct from new.contact_email then
        raise exception 'organisation_membership: a recorded address is written once; erase it and record again, never edit it in place'
            using errcode = 'insufficient_privilege';
    end if;

    return new;
end;
$$;

comment on function public.organisation_membership_contact_email_ratchet() is
    'ADR-0057 — the write-once ratchet on organisation_membership''s recorded address, enforced on the TABLE so no function can forget it. Erasure always passes but may not withdraw the member''s objection. A CONFIRMED address is never overwritten by a ''snapshot''. An existing value is never edited in place.';

revoke execute on function public.organisation_membership_contact_email_ratchet() from public, anon;

-- No CREATE TRIGGER IF NOT EXISTS in Postgres; drop+recreate keeps this idempotent.
drop trigger if exists organisation_membership_contact_email_ratchet
    on public.organisation_membership;
create trigger organisation_membership_contact_email_ratchet
    before update on public.organisation_membership
    for each row execute function public.organisation_membership_contact_email_ratchet();

-- ===========================================================================
-- (5) THE BACKFILL. One shot, over rows that predate the column.
--
--     It runs AFTER the ratchet on purpose: the backfill is itself the proof that
--     the ratchet admits a legitimate write.
--
--     Honest about what it is. These seven joined by BEARER CODE, so no address
--     was ever part of forming the relationship; this goes and fetches one after
--     the fact. That is exactly what 'snapshot' means and why the provenance
--     column exists — so nobody later mistakes these for addresses somebody proved.
--
--     It is REQUIRED, not merely convenient: accept_organisation_invitation
--     short-circuits on an already-active member before the bind, so re-inviting
--     the seven writes nothing at all. Without this they stay UUIDs indefinitely.
--
--     Reads auth.users.email, NOT account.auth_ref — see the shape CHECK above.
--
--     Five guards, each mirroring a rule the feature keeps elsewhere:
--       contact_email is null       idempotent; a replay is a no-op and can never
--                                   clobber a later 'confirmed' back to a snapshot
--       contact_email_forgotten_at  replay-safety: never records over an objection
--       m.state = 'active'          matches remove_organisation_member's erasure
--       a.closed_at is null         matches close_account's erasure
--       email_confirmed_at not null ADR-0046 §2.2: exclude the VALUE, not the MEMBER
--
--     Measured read-only on staging 2026-08-08 before writing this: 7 membership
--     rows across 2 organisations and 5 accounts, all 7 active, all 7 satisfying
--     every guard, 0 needing case-normalisation. This writes 7 and leaves none
--     unresolved. Staging is a thin sample — 5 of the 7 are one seeded
--     organisation of all-admins created in a single microsecond, and there is NO
--     live data behind any interesting branch. Those are exercised transactionally
--     in supabase/tests/0112_organisation_member_contact_email.test.sql.
-- ===========================================================================
update public.organisation_membership m
   set contact_email             = lower(btrim(u.email::text)),
       contact_email_provenance  = 'snapshot',
       contact_email_recorded_at = now()
  from public.account a
  join auth.users u on u.id = a.id
 where a.id = m.account_id
   and m.contact_email is null
   and m.contact_email_forgotten_at is null
   and m.state = 'active'
   and a.closed_at is null
   and u.email is not null
   and u.email_confirmed_at is not null
   and btrim(u.email::text) <> '';

-- ===========================================================================
-- (6) THE ROSTER READ. Return type widens, so drop + create.
--
--     CREATE OR REPLACE refuses a return-type change, so this needs a deliberate
--     drop — not idempotent, therefore not a canonical-file operation
--     (supabase/schema/README.md).
--
--     THE GRANTS BELOW ARE NOT OPTIONAL. A drop resets the ACL to the PostgreSQL
--     default, and Supabase's default privileges grant EXECUTE to anon explicitly
--     on every new function in `public` (0089's own header says so). Migration
--     0018 dropped and recreated create_account without restating them and it was
--     executable by public and anon until 0032 repaired it. "The canonical file
--     will fix it" is not available: staging applies migrations by hand via the
--     MCP and a human replays the function files afterwards, and the gap between
--     those two acts is a window in which a PII read is anon-executable on a live
--     database. 0052 is the in-repo idiom — it drops list_my_clicks and
--     list_click_members and restates both.
--
--     THE READ DOES NOT TOUCH auth.users AND MUST NEVER START. The address comes
--     off the membership row, written at the moments in §4. Anyone adding a join
--     here to "freshen" the value is undoing the founder decision this column
--     exists to implement. Test case N asserts it structurally.
--
--     IT DOES JOIN public.account, for closed_at only, and LEFT so the roster
--     cannot lose a row to a join even though the FK makes that unreachable.
--
--     ROW SEMANTICS ARE UNCHANGED. No closed_at filter, no state filter. A closed
--     account still lists and a removed member still lists — an admin must see who
--     holds a seat in order to take it back, and reinstatement is only reachable
--     from that row. Quietly starting to hide rows would be a visible behaviour
--     change smuggled in with an email column. The closed account's ADDRESS is
--     absent because close_account erased it, and the CASE below is defence in
--     depth for a row closed before 0112 shipped.
--
--     contact_email_status IS RETURNED FROM THE SERVER rather than inferred in the
--     browser, because escapeHtml(null) renders "" — a silently blank PII cell,
--     which is both a no-silent-fallback violation and exactly the "a made-up
--     label would be worse" failure the shipped copy warns against. A closed
--     vocabulary makes every empty cell explain itself.
-- ===========================================================================
drop function if exists public.list_organisation_members(uuid);

create function public.list_organisation_members(p_organisation_id uuid)
returns table (
    account_id                uuid,
    role                      public.organisation_role,
    state                     public.organisation_member_state,
    joined_at                 timestamptz,
    removed_at                timestamptz,
    contact_email             text,
    contact_email_provenance  public.organisation_contact_provenance,
    contact_email_recorded_at timestamptz,
    contact_email_status      text
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id,
           m.role,
           m.state,
           m.joined_at,
           m.removed_at,
           case when a.closed_at is null then m.contact_email             end as contact_email,
           case when a.closed_at is null then m.contact_email_provenance  end as contact_email_provenance,
           case when a.closed_at is null then m.contact_email_recorded_at end as contact_email_recorded_at,
           case
               when a.closed_at is not null                  then 'account_closed'
               when m.contact_email is not null              then 'on_record'
               when m.contact_email_forgotten_at is not null then 'forgotten_at_member_request'
               else 'none_recorded'
           end as contact_email_status
      from public.organisation_membership m
      left join public.account a on a.id = m.account_id
     where m.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by m.joined_at;
$$;

comment on function public.list_organisation_members(uuid) is
    'ADR-0055 / ADR-0057 — the admin roster read. Non-admins get an empty result, not an error. Returns the address this Organisation RECORDED (never a live resolution of auth.users), its provenance and its date, plus contact_email_status — on_record / none_recorded / forgotten_at_member_request / account_closed — so an empty cell explains itself. Row semantics are unchanged from 0104: closed and removed members still list.';

revoke execute on function public.list_organisation_members(uuid) from public, anon;
grant  execute on function public.list_organisation_members(uuid)  to authenticated;

-- The assertion is what makes a grant regression fail the DEPLOY rather than only
-- a test. has_function_privilege('anon', ...) also catches a grant to PUBLIC,
-- because every role inherits PUBLIC's privileges.
do $$
begin
    if has_function_privilege('anon', 'public.list_organisation_members(uuid)', 'EXECUTE') then
        raise exception 'list_organisation_members is anon-executable after the recreate: the 0018 grant-loss shape has recurred';
    end if;
    if not has_function_privilege('authenticated', 'public.list_organisation_members(uuid)', 'EXECUTE') then
        raise exception 'list_organisation_members is not executable by authenticated after the recreate';
    end if;
end $$;
