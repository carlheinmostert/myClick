-- 0133_one_audit_log.sql
--
-- A41 (founder decision, 2026-08-15). THERE IS ONLY ONE AUDIT LOG.
--
-- Carl: "there's only one audit log. I never approved a separate audit log for an
-- organization."
--
-- Since A24 the repo has shipped TWO real audit tables. public.audit_log (0011) is the
-- operator-side feed every RPC family writes to. public.organisation_audit_log (0123) is
-- the Seat-Admin-visible monetary-impact feed. Twelve functions write to BOTH, with the
-- SAME action string and, in nine of the twelve, byte-identical detail. One function
-- (set_organisation_member_licence) writes only to the Organisation one. That is not two
-- logs serving two purposes; it is one log written twice.
--
-- ===========================================================================
-- WHY AN ORGANISATION-SHAPED LOG WAS THE WRONG SHAPE, AND NOT MERELY A DUPLICATE
-- ===========================================================================
-- The duplication is the visible half. The structural half is that audit is owed to
-- accounts that are in NO Organisation at all -- somebody who bought a licence on Apple
-- and belongs to nothing. A table keyed on a NOT NULL organisation_id can never hold that
-- person's row, so the split guaranteed a permanent hole rather than merely a redundancy.
-- Five licence functions (sync_subscription, accept_licence, assign_licence,
-- revoke_licence, transfer_licence) have written NOTHING since 0010 for exactly this
-- reason: there was no log with a shape that fitted them. They gain their rows in the
-- canonical function files alongside this migration.
--
-- ===========================================================================
-- WHAT REPLACES THE SECOND TABLE: AN AUDIENCE, NOT A SECOND TABLE
-- ===========================================================================
-- audit_log gains organisation_id, invoice_number, and an AUDIENCE. Audience is a
-- LADDER OF REACH, not a label, and reading it that way is what makes the readers
-- correct:
--
--   operator      the service role, and nobody else. There is no client RPC that
--                 returns one of these rows.
--   organisation  that Organisation's Seat-Admins, through list_organisation_audit_log
--                 -- AND the operator, who reads the table directly.
--   click         that Click's admins, through fetch_audit_log -- AND the operator.
--
-- So collapsing a dual-write pair to a single audience='organisation' row loses the
-- operator nothing: they had two rows and now read the one. It is the school's reach
-- that the column widens, and only where a school was already meant to see the event.
--
-- ===========================================================================
-- THE BACKFILL, AND THE HOLE IT CLOSES
-- ===========================================================================
-- Carl decided the historical rows come across rather than being abandoned: "a school
-- finding a hole in its own audit trail is worse than a school seeing old rows."
--
-- The hole is real and list_organisation_audit_log's own header named it -- "Ship-forward
-- only -- there is no backfill." Every organisation event before A24 landed in audit_log
-- with click_id NULL, where fetch_audit_log's `click_id = p_click_id` could never match
-- it (NULL is never equal to anything), so no school has ever been able to see its own
-- first weeks. Those rows are promoted here.
--
-- THE TWIN TEST IS WHAT STOPS THE PROMOTION DOUBLE-COUNTING. Where a pre-existing
-- audit_log row already HAS a partner in organisation_audit_log, the school can already
-- see the event through the partner, so promoting the audit_log row too would show it the
-- same event twice. The partner-bearing rows therefore stay 'operator' and the partner
-- carries the school's view.
--
-- The test is exact rather than approximate, and that is a property of how the pairs were
-- written, not a tolerance. Both inserts default created_at to now(), which in Postgres is
-- transaction_timestamp() -- one value for the whole transaction -- and both writes are in
-- the same transaction by construction (_organisation_audit_append is fail-loud, so the
-- pair either both land or neither does). A partner is therefore an exact equality on
-- (organisation, action, created_at). Where several rows share that key the test still
-- answers the only question it is asked -- "is this event already visible to the school" --
-- because it is an EXISTS over a set, never a pairing.
--
-- MEASURED ON STAGING BEFORE WRITING THIS (2026-08-18):
--   audit_log                        168 rows  (0 with a click_id; 153 organisation-shaped)
--   organisation_audit_log           133 rows
--   organisation-shaped WITH a twin  132  -> stay 'operator'
--   organisation-shaped WITHOUT one   21  -> promoted to 'organisation'
--   organisation_audit_log rows       133  -> migrated in as 'organisation'
--                                            (132 twinned + 1 organisation.licence_set,
--                                             which has no twin because
--                                             set_organisation_member_licence never
--                                             wrote to audit_log at all)
-- After: audit_log holds 301 rows. A Seat-Admin's list goes from 133 to 154 -- the 21
-- rows that were unreachable are exactly what they gain. Nothing is shown twice.
--
-- Production has no organisation_audit_log and no audit rows, so there it is a no-op.
--
-- ONE CONSEQUENCE OF THAT PROMOTION IS NAMED HERE RATHER THAN LEFT TO BE DISCOVERED.
-- Five organisation writers never paired with the retired table and are outside A41's
-- scope: create_organisation, accept_organisation_invitation (organisation.member_joined),
-- sync_organisation_subscription, _light_sponsored_receive and withdraw_stream_sponsorship.
-- Their existing rows have no partner, so 3c promotes them and a Seat-Admin will see, for
-- instance, the four organisation.member_joined rows already on staging — while a member
-- joining TOMORROW still writes an operator-audience row that the same admin will not see.
--
-- That is exactly what was decided and no more: Carl's decision was about the historical
-- rows, and the writers in scope were the pairs. Widening the audience of five further
-- writers would change what schools are shown for events nobody has reviewed, which is a
-- decision rather than an implementation detail. It is flagged as owed alongside A42
-- rather than taken here, and the alternative -- withholding the history to keep the two
-- eras consistent -- loses the school its first weeks to preserve a symmetry nobody asked
-- for.
--
-- ONE OF THE FIVE WAS FOLLOWED THROUGH BEFORE THIS WAVE SHIPPED, and the sentence above
-- about "a member joining TOMORROW" no longer describes the code -- it describes the state
-- this migration left behind, which is why it is kept rather than rewritten. Carl took the
-- decision the paragraph above says is a decision: accept_organisation_invitation now
-- writes organisation.member_joined at audience 'organisation', so history and future
-- agree for joining. It is ONE row promoted, not a second row appended, because a dual
-- write under one action string is the thing this migration exists to abolish. Nothing
-- here changed: the writer is a canonical function file (ADR-0050) and needed no migration.
-- The OTHER FOUR -- create_organisation, sync_organisation_subscription,
-- _light_sponsored_receive and withdraw_stream_sponsorship -- are untouched and still owed
-- the same decision, still alongside A42.
--
-- MIGRATED ROWS KEEP THEIR PRIMARY KEY. Inserting each organisation_audit_log row under
-- its own id, with `on conflict (id) do nothing`, makes the whole backfill re-runnable to
-- the same result rather than merely applied-once, and keeps any id an operator has
-- already quoted pointing at the same event.
--
-- ===========================================================================
-- AND THE SECOND TABLE IS DROPPED, NOT LEFT STANDING
-- ===========================================================================
-- Carl's second decision. An empty table left in place is an invitation for the next
-- writer to use it and re-split the log this migration just merged. _organisation_audit_append
-- becomes a raise stub in its canonical file so a caller that survives anywhere fails loud
-- rather than writing into nothing.
--
-- RETENTION IS DELIBERATELY NOT BUILT HERE. A29 put a removed member's recorded address in
-- the Organisation log on the reasoning that THAT log was erasable and audit_log was not.
-- Unifying them means the address is now held under audit's retention, which is indefinite
-- until a policy lands. That is consistent with the carve-out already settled -- erasure
-- clears the TRANSACTIONAL environment, the AUDIT environment is retained for child-safety
-- traceability -- and the retention column is backlogged as A42 rather than invented here.
-- The public copy is corrected in this same change rather than deferred.
--
-- Canonical function bodies (_audit_append, _organisation_audit_append, fetch_audit_log,
-- list_organisation_audit_log, list_organisation_flow_topups, the thirteen collapsed
-- writers and the five licence functions) land via the ADR-0050 re-apply after this
-- migration. Tables, columns, types, indexes and the data move are migration work.

-- ---------------------------------------------------------------------------
-- 1. The audience type.
-- ---------------------------------------------------------------------------
do $$
begin
    if not exists (
        select 1 from pg_type t
          join pg_namespace n on n.oid = t.typnamespace
         where n.nspname = 'public' and t.typname = 'audit_audience'
    ) then
        create type public.audit_audience as enum ('operator', 'organisation', 'click');
    end if;
end;
$$;

comment on type public.audit_audience is
    'A41 - who may READ an audit_log row, as a ladder of reach. operator: service role only. organisation: that Organisation''s Seat-Admins, and the operator. click: that Click''s admins, and the operator. The operator reads the table directly and therefore sees every row at every audience; the column widens reach, it never withholds from the operator.';

-- ---------------------------------------------------------------------------
-- 2. The columns the merge needs.
--
--    organisation_id cascades on delete, matching click_id on this same table and
--    organisation_id on the table being retired. An Organisation's disappearance takes
--    its audit rows with it in both designs; nothing new is decided here.
--
--    invoice_number arrives verbatim from 0123, including its meaning: null until billing
--    exists, and a basket seat-change request is an Order that carries one later.
-- ---------------------------------------------------------------------------
alter table public.audit_log
    add column if not exists organisation_id uuid references public.organisation (id) on delete cascade;

alter table public.audit_log
    add column if not exists invoice_number text;

alter table public.audit_log
    add column if not exists audience public.audit_audience;

-- ---------------------------------------------------------------------------
-- 3. Stamp the audience of every row that already exists.
--
--    The rules below reproduce today's REACHABILITY exactly, except for the one
--    promotion Carl asked for. Nothing here changes what an operator can see, and the
--    only client-visible change is the promotion in 3c.
-- ---------------------------------------------------------------------------

-- 3a. A row with a Click is a Click row. fetch_audit_log has always returned these to
--     that Click's admins, so 'click' restates what is already true.
update public.audit_log
   set audience = 'click'
 where audience is null
   and click_id is not null;

-- 3b. Organisation-shaped rows whose event the school can ALREADY see through a partner
--     in organisation_audit_log. They stay operator-side; the partner migrated in step 4
--     is the school's copy. Promoting these as well is precisely the double count that
--     would make list_organisation_flow_topups report every top-up twice.
update public.audit_log a
   set audience        = 'operator',
       organisation_id = a.target_id
 where a.audience is null
   and a.click_id is null
   and a.target_kind = 'organisation'
   and exists (select 1 from public.organisation o where o.id = a.target_id)
   and exists (
       select 1 from public.organisation_audit_log g
        where g.organisation_id = a.target_id
          and g.action          = a.action
          and g.created_at      = a.created_at);

-- 3c. THE PROMOTION. Organisation-shaped rows with no partner: the school's own history
--     from before A24 existed, which no client has ever been able to reach. This is the
--     hole Carl decided to close.
update public.audit_log a
   set audience        = 'organisation',
       organisation_id = a.target_id
 where a.audience is null
   and a.click_id is null
   and a.target_kind = 'organisation'
   and exists (select 1 from public.organisation o where o.id = a.target_id);

-- 3d. Everything else is operator-side, which is what it already was: no Click to gate it
--     and no Organisation to route it to. person.deleted rows are the live example.
--
--     An organisation-shaped row whose Organisation NO LONGER EXISTS lands here rather
--     than in 3b or 3c, and keeps a null organisation_id. That is not a fallback swallowing
--     a bad reference -- it is the same end state the cascade added in step 2 produces for
--     every row written after today, reached one migration late. (Zero such rows on staging.)
update public.audit_log
   set audience = 'operator'
 where audience is null;

-- ---------------------------------------------------------------------------
-- 4. Move organisation_audit_log's rows in, then retire the table.
--
--    Guarded on the table's existence so a from-zero replay, a re-run, and a database
--    that never had it all reach the same place.
-- ---------------------------------------------------------------------------
do $$
begin
    if to_regclass('public.organisation_audit_log') is null then
        return;
    end if;

    -- target_kind / target_id are filled to match the shape the operator-side rows have
    -- always used for an Organisation event, so one console reader handles both eras.
    insert into public.audit_log
        (id, click_id, organisation_id, actor_id, action, target_kind, target_id,
         detail, invoice_number, audience, created_at)
    select g.id,
           null,
           g.organisation_id,
           g.actor_id,
           g.action,
           'organisation',
           g.organisation_id,
           g.detail,
           g.invoice_number,
           'organisation'::public.audit_audience,
           g.created_at
      from public.organisation_audit_log g
    on conflict (id) do nothing;

    drop table public.organisation_audit_log;
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. NOT NULL, with no default, and that combination is the point.
--
--    Every write goes through _audit_append, which now decides the audience explicitly.
--    A default would let a future direct INSERT pick one by accident and, if it guessed
--    'operator', hide a school's row from the school with nothing said. No default means
--    such an insert fails loud instead.
-- ---------------------------------------------------------------------------
alter table public.audit_log
    alter column audience set not null;

-- ---------------------------------------------------------------------------
-- 6. Indexes matching the three reads.
-- ---------------------------------------------------------------------------
create index if not exists audit_log_organisation_idx
    on public.audit_log (organisation_id, created_at desc)
    where organisation_id is not null;

create index if not exists audit_log_audience_idx
    on public.audit_log (audience, created_at desc);

-- ---------------------------------------------------------------------------
-- 7. Retire the old _audit_append signature.
--
--    _audit_append gains three arguments (audience, organisation_id, invoice_number) in
--    its canonical file. `create or replace` cannot replace a function with a different
--    argument list -- it creates a SECOND one -- and the old five-argument version would
--    then still exist, still insert without an audience, and WIN overload resolution for
--    every five-argument call, because an exact arity match beats one reached through
--    defaults. Every legacy call would fail the NOT NULL above at runtime.
--
--    Dropping a signature is a database object change, so it lives here rather than in the
--    canonical file, following 0113, 0078 and 0058. plpgsql bodies carry no dependency on
--    the functions they call, so the callers are undisturbed until the ADR-0050 re-apply
--    that follows this migration replaces them.
-- ---------------------------------------------------------------------------
drop function if exists public._audit_append(uuid, text, text, uuid, jsonb);

-- ---------------------------------------------------------------------------
-- 8. Prose.
-- ---------------------------------------------------------------------------
comment on table public.audit_log is
    'A41 - THE audit log. One table for every audience: Click events, Organisation events, and operator-only events, separated by the audience column rather than by a second table. Server-side and append-only; _audit_append is the only writer and clients have no table grant. Deny-all RLS. organisation_audit_log (0123) was merged in here on 2026-08-18 and dropped, because audit is also owed to accounts that belong to no Organisation at all -- somebody who bought a licence on Apple -- and a table keyed on a NOT NULL organisation_id could never hold that person''s row. RETAINED INDEFINITELY: erasure clears the transactional environment, and this is the audit environment, kept for child-safety traceability. A retention column is owed and backlogged as A42; until it lands, a removed member''s recorded address on an organisation.member_removed row persists here.';

comment on column public.audit_log.audience is
    'A41 - who may READ this row, as a ladder of reach rather than a label. operator: service role only, no client RPC returns it. organisation: that Organisation''s Seat-Admins through list_organisation_audit_log, and the operator. click: that Click''s admins through fetch_audit_log, and the operator. NOT NULL and deliberately WITHOUT a default: a direct insert that omits it must fail rather than silently guess an audience that could hide a school''s own row from the school.';

comment on column public.audit_log.organisation_id is
    'A41 - the Organisation this row is about, where there is one. Set on every organisation-shaped row, whatever its audience, so the operator can filter by Organisation without parsing target_id. fetch_audit_log requires it to be NULL, so a Click admin cannot reach an organisation row by construction rather than by the accident of a null comparison.';

comment on column public.audit_log.invoice_number is
    'A41, carried over from 0123 unchanged. Null until billing exists. A basket seat-change request is an Order and will carry an invoice number when invoices do. Taken at INSERT and never back-filled: the log is append-only, so an invoice raised later arrives on a LATER row.';
