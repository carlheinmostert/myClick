-- 0112_organisation_member_contact_email.sql
--
-- ADR-0057 — THE ADDRESS AN ORGANISATION HAS ON RECORD FOR ONE OF ITS MEMBERS.
--
-- ===========================================================================
-- POSTURE-CRACKING. Read ADR-0057 before touching this.
-- ===========================================================================
-- This is the first column the schema holds AS a natural person's contact address
-- and READS as one. It falsifies an unqualified sentence carried in PROTOCOL.md
-- §5.1/§5.9 (separate repo, myclick-protocol), ADR-0046 §2.3/§3/§5, ADR-0056
-- §2.2/§3/§5, and docs/legal/DPIA-note-818-admin-verified-emails.md §9/§12 — "no
-- contact PII is stored in the app schema ... no column, no table, no roster".
-- Those amendments ship WITH this migration (CLAUDE.md: the triggering feature
-- ships its own protocol updates). It must not land without them.
--
-- BE PRECISE, OR BE CAUGHT. The line was never clean, in TWO ways, and a reviewer
-- finds both in minutes:
--
--   account.auth_ref     `text not null` since 0001. With auth_provider='email'
--                        it holds whatever the client registered with, which for
--                        most accounts IS their address (3 of 5 on staging; the
--                        other 2 hold their own account UUID). It is an
--                        AUTHENTICATION IDENTIFIER: unvalidated text that keys the
--                        account to its provider, and nothing reads it as a way to
--                        reach or to name anybody.
--   organisation.billing_email
--                        `text not null` since 0104. A BUSINESS address on a
--                        commercial record, of the kind an invoice goes to. The
--                        Organisation is outside the encryption boundary by design
--                        (ADR-0055), precisely so the server can bill it.
--
-- So do NOT let the ADR or the protocol amendment say "the first contact address
-- in the schema". The honest claim is the narrower one above: first held as, and
-- read as, a person's contact address — which is why it carries a provenance and
-- a date, things a contact record needs and an authentication key does not.
--
-- WHY A STORED VALUE, NOT A LOOKUP (founder decision, 2026-08-06/08). A live read
-- shows whatever the account holds right now and would silently follow an address
-- change this Organisation was never given. A stored value is a historical fact
-- about ONE relationship. It carries a date and a provenance.
--
-- Nothing in the shipped client can change an account's address today (no
-- email-change RPC exists, and no call site reaches GoTrue's updateUser), so
-- drift is a FUTURE risk rather than a demonstrated one. The decision rests on
-- the historical-fact framing, which stands on its own. Do not overstate it.
--
-- WHAT THIS DELIBERATELY DOES NOT SHIP: a member-facing erasure right over the
-- address an Organisation holds for them. Storing a person's address incurs one,
-- and ADR-0057 §8 records it as OWED rather than declined. It is not here because
-- the version that was written did not work — its restore path refused exactly
-- the caller it existed to serve — and a half-working erasure that tells a member
-- their address is gone while the console still shows it is worse than not
-- shipping it yet. Do not add one without reading ADR-0057 §8 first.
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
    add column if not exists contact_email             text,
    add column if not exists contact_email_provenance  public.organisation_contact_provenance,
    add column if not exists contact_email_recorded_at timestamptz;

comment on column public.organisation_membership.contact_email is
    'ADR-0057 — the address this Organisation has on record for this member. A SNAPSHOT, never a live resolution: it is a historical fact about THIS relationship and deliberately does not follow a later change to the account. Only ever an address auth.users had CONFIRMED (ADR-0046 §2.2''s rule, applied to a write). Normalised to lower(btrim(...)) and held to that by organisation_membership_contact_email_shape. NULL is an ordinary, permanent state, not a pending one. Erased only when the account itself closes.';
comment on column public.organisation_membership.contact_email_provenance is
    'ADR-0057 — how the address got here. ''snapshot'': read off the account; nobody proved anything to this Organisation. ''confirmed'': the person proved control by redeeming an invitation addressed to it — reserved for invite-by-email, nothing writes it yet. Both are GoTrue-confirmed addresses; the difference is who verified it for whom. NEVER a gate: nothing refuses an action because a provenance is ''snapshot'', or the backfilled rows become second-class members for a reason nobody decided.';
comment on column public.organisation_membership.contact_email_recorded_at is
    'ADR-0057 — when the Organisation obtained the address. NOT joined_at: the 0112 backfill recorded existing members'' addresses months after they joined, and after 0112 those two stamps differ on every pre-existing row. This is where a retention period starts counting and how an admin judges whether a snapshot is stale. A RECORD, never a comparison operand.';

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
end $$;

-- ===========================================================================
-- (4) THE RATCHET. Write-once lives on the TABLE, not inside a function, so the
--     next function somebody writes inherits it without reading anything.
--
--     THIS IS NOT LEFTOVER SCAFFOLDING FROM THE ERASURE RIGHT. It enforces the
--     one property the snapshot cannot do without: a recorded address, its
--     provenance and its date are written together, once, and thereafter the only
--     permitted move is erasing all three. An in-place edit of the address would
--     produce a row whose recorded_at describes a value that came from somewhere
--     else; a silently rewritten provenance would make the marker worthless; and a
--     date moved under an unchanged address is the first of those reached from the
--     other direction, re-ageing a stale snapshot into a fresh-looking one. All
--     three raise. ALL THREE COLUMNS ARE COMPARED, which the guard originally did
--     not do -- see the note on the final IF below.
--
--     Function body defined HERE (0078 precedent) because the trigger binding is
--     a migration object and CREATE TRIGGER resolves the function at creation.
--     supabase/schema/functions/organisation_membership_contact_email_ratchet.sql
--     carries the identical body from now on; this copy becomes inert history.
--
--     UPDATE only. The two CHECKs above govern INSERT, and there is no prior
--     state to ratchet against on a row that did not exist.
-- ===========================================================================
create or replace function public.organisation_membership_contact_email_ratchet()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if new.contact_email             is not distinct from old.contact_email
   and new.contact_email_provenance  is not distinct from old.contact_email_provenance
   and new.contact_email_recorded_at is not distinct from old.contact_email_recorded_at then
        return new;                              -- not our business
    end if;

    -- ERASURE IS NEVER REFUSED. close_account travels this branch and must never
    -- be blocked by a rule about writes. The triple CHECK already guarantees the
    -- other two columns went null with it.
    if new.contact_email is null then
        return new;
    end if;

    -- FIRST RECORD. Nothing to ratchet against.
    if old.contact_email is null then
        return new;
    end if;

    -- WRITE-ONCE. Erase and record again; never edit in place. This is what stops
    -- a future writer quietly replacing a value an admin has already acted on --
    -- including replacing a 'confirmed' address with one merely read off the
    -- account, which is the same defect wearing the provenance column's clothes.
    -- When invite-by-email needs to upgrade a 'snapshot' to 'confirmed' in place,
    -- that is a NAMED exception and belongs in its own ADR, not in a quiet
    -- loosening here.
    --
    -- ALL THREE COLUMNS, NOT TWO. recorded_at is guarded on the same line as the
    -- other two because it is the column the console asks an admin to TRUST: the
    -- shipped copy tells them to check the date before acting on the address. A
    -- guard over the address and the provenance alone let an UPDATE that touched
    -- only recorded_at through -- it cleared the all-three early-out, cleared both
    -- null branches, and then arrived here with nothing to compare. The date could
    -- be moved to any value at all on a row already holding an address, which
    -- silently re-ages a stale snapshot into a fresh-looking one and makes the
    -- staleness judgement the copy asks for worthless. A recorded_at that can move
    -- under a fixed address is exactly the "recorded_at describes a value that came
    -- from somewhere else" defect this trigger exists to prevent, arrived at from
    -- the other direction.
    if old.contact_email             is distinct from new.contact_email
    or old.contact_email_provenance  is distinct from new.contact_email_provenance
    or old.contact_email_recorded_at is distinct from new.contact_email_recorded_at then
        raise exception 'organisation_membership: a recorded address, its provenance and its date are written once; erase them and record again, never edit in place'
            using errcode = 'insufficient_privilege';
    end if;

    return new;
end;
$$;

comment on function public.organisation_membership_contact_email_ratchet() is
    'ADR-0057 — the write-once ratchet on organisation_membership''s recorded address, enforced on the TABLE so no function can forget it. A recorded address, its provenance and its date are written once; erasure always passes; an in-place edit of ANY of the three raises — including a date moved under an unchanged address, which would silently re-age a stale snapshot.';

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
--     Honest about what it is. These members joined by BEARER CODE, so no address
--     was ever part of forming the relationship; this goes and fetches one after
--     the fact. That is exactly what 'snapshot' means and why the provenance
--     column exists — so nobody later mistakes these for addresses somebody proved.
--
--     It is REQUIRED, not merely convenient: accept_organisation_invitation
--     short-circuits on an already-active member before the bind, so re-inviting
--     an existing member writes nothing at all. Without this they stay UUIDs
--     indefinitely.
--
--     Reads auth.users.email, NOT account.auth_ref — see the shape CHECK above.
--
--     Four guards, each mirroring a rule the feature keeps elsewhere:
--       contact_email is null       idempotent; a replay is a no-op and can never
--                                   clobber a later 'confirmed' back to a snapshot
--       m.state = 'active'          a removed member's row is a historical record
--                                   of a relationship that ended; do not go and
--                                   fetch a fresh address for it now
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
--     change smuggled in with an email column.
--
--     A REMOVED MEMBER KEEPS THEIR ADDRESS, deliberately. Erasing it on removal
--     produced a row indistinguishable from a member who never had one — an admin
--     saw a raw UUID beside "No address on record", which was false. It also was
--     not a privacy control: reinstatement re-read the address straight back off
--     the account, so the "erasure" was one click deep against the only party it
--     constrained. The address is a historical fact about a relationship, exactly
--     like the membership row it sits on, and both end together when the ACCOUNT
--     closes. See ADR-0057 §6.
--
--     contact_email_status IS RETURNED FROM THE SERVER rather than inferred in the
--     browser, because escapeHtml(null) renders "" — a silently blank PII cell,
--     which is both a no-silent-fallback violation and exactly the "a made-up
--     label would be worse" failure the shipped copy warns against. A closed
--     vocabulary makes every empty cell explain itself.
--
--     THE ADMIN GATE IS INLINED HERE, AND ONLY HERE. The canonical file calls
--     public.is_organisation_admin(p_organisation_id); this copy spells the same
--     predicate out. That is not duplication for its own sake — the migration
--     CANNOT call the helper:
--
--       * is_organisation_admin is homed ONLY in
--         supabase/schema/functions/is_organisation_admin.sql. No migration
--         creates it (`git grep is_organisation_admin -- supabase/migrations`
--         finds nothing but this file).
--       * CI and the staging deploy both apply migrations FIRST and the canonical
--         function set SECOND — the same ordering the backfill note above cites.
--       * check_function_bodies is `on` (verified on staging 2026-08-08), so
--         Postgres parse-analyses a `language sql` body at CREATE time and
--         resolves every function it calls. It does not defer that to first
--         execution the way a plpgsql body would.
--
--     So the committed-as-called version aborts a from-zero replay right here
--     with `42883 function public.is_organisation_admin(uuid) does not exist`,
--     taking the whole chain — and therefore every SQL test — with it. Verified
--     directly: with the helper dropped inside a rolled-back transaction, the
--     calling body raises 42883 and this inlined body creates cleanly.
--
--     THE INLINE IS SEMANTICALLY IDENTICAL to is_organisation_admin.sql, the
--     organisation-state leg included. Dropping `o.state = 'active'` would leave
--     a window between the migration apply and the canonical apply in which a
--     suspended Organisation's admins could still read the roster — a quieter
--     gate, which is exactly the failure mode founder decision D7 exists to
--     prevent.
--
--     THE ALTERNATIVE WAS REJECTED: homing is_organisation_admin in a migration
--     that sorts before 0112 means either inserting a new ordinal below 0104 or
--     editing 0104 in place, and 0104 is already applied on staging and
--     production. Both rewrite applied history, which this repo treats as a
--     founder call rather than a fix a feature branch makes in passing (#757,
--     and the same note in .github/workflows/supabase-sql-tests.yml). The
--     canonical apply CREATE-OR-REPLACEs this body moments later in both CI and
--     deploy, so the live end state is identical either way — only the
--     replayability differs, and only this way replays.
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
               when a.closed_at is not null     then 'account_closed'
               when m.contact_email is not null then 'on_record'
               else 'none_recorded'
           end as contact_email_status
      from public.organisation_membership m
      left join public.account a on a.id = m.account_id
     where m.organisation_id = p_organisation_id
       -- public.is_organisation_admin(p_organisation_id), spelled out: the helper
       -- is canonical-only and does not exist yet at migration-apply time. See the
       -- header block above. The canonical file restores the call.
       and exists (
             select 1
               from public.organisation_membership me
               join public.organisation o
                 on o.id = me.organisation_id
              where me.organisation_id = p_organisation_id
                and me.account_id = auth.uid()
                and me.role  = 'admin'
                and me.state = 'active'
                and o.state  = 'active'
           )
     order by m.joined_at;
$$;

comment on function public.list_organisation_members(uuid) is
    'ADR-0055 / ADR-0057 — the admin roster read. Non-admins get an empty result, not an error. Returns the address this Organisation RECORDED (never a live resolution of auth.users), its provenance and its date, plus contact_email_status — on_record / none_recorded / account_closed — so an empty cell explains itself. Row semantics are unchanged from 0104: closed and removed members still list.';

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
