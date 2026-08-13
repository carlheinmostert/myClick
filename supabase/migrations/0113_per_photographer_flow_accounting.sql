-- 0113_per_photographer_flow_accounting.sql
--
-- ADR-0042 §2.5 / ADR-0055 §2.3, AS AMENDED 2026-08-09 (commit d0fa80d1). A
-- photographer's 200 GB belongs to the ACCOUNT HOLDING THE SEAT and no colleague
-- can spend it. The Organisation pools exactly one thing — the prepaid Flow
-- Expansion Pack, as a single global balance with no per-photographer carve-outs,
-- drawn on first-come by whoever overflows first. Exhaustion, the ~80% / ~90%
-- warnings, the grace window and the publishing pause therefore run PER
-- PHOTOGRAPHER: one teacher running out must not stop a colleague publishing.
--
-- THIS IS A RE-ROUTE, NOT A SECOND LEDGER, and that is the whole reason it is
-- safe. public.flow_usage_period has metered publishers per account since
-- 0076_flow_delivery_meter.sql; every publisher with no organisation seat has been
-- counted there the whole time. What that table has never carried is a
-- DENOMINATOR, a FIRST-CROSSING INSTANT and a PAUSE — those exist only at
-- organisation scope, on public.organisation_flow_period, added by 0107. This file
-- moves those three facts down one level, onto the rows that already hold the
-- bytes. There is still exactly ONE accumulator in the design (bytes_used) and the
-- drawdown is still arithmetic over it.
--
-- WHAT THIS FILE OWNS, and nothing else: columns, an index, a data backfill, a
-- data re-anchor, three `drop function`s and table/column comments. Not one line
-- of function BODY is created here. The bodies live in supabase/schema/functions/
-- and are edited in place (ADR-0050).
--
-- IT CALLS NO CANONICAL-FILE HELPER, DELIBERATELY. Migrations apply BEFORE the
-- canonical function set, so a migration that calls a helper only defined in
-- schema/functions/ aborts a from-zero replay with 42883 (check_function_bodies is
-- on). Where this file needs a predicate a helper would give it, it INLINES it —
-- the same discipline 0112 applied when it inlined the admin predicate inside its
-- own copy of list_organisation_members.
--
-- ===========================================================================
-- (1) THE FOUR NEW FACTS ON public.flow_usage_period, AND WHY NONE IS DERIVABLE
-- ===========================================================================
--
--   organisation_id      A CLOSED period's attribution genuinely cannot be
--                        reconstructed from the licence table, and this is the
--                        column the whole re-route rests on. Three shipped
--                        behaviours destroy the evidence:
--                        remove_organisation_member NULLS assignee_id (asserted at
--                        supabase/tests/0108_organisation_sponsored_receive.test.sql
--                        case N), transfer_licence moves a seat between accounts,
--                        and public.licence carries no history at all. On top of
--                        that _flow_pool_for_publisher breaks a multi-org tie on
--                        licence.created_at, so revoke-and-reissue flips which
--                        organisation a closed period would resolve to. A stored
--                        attribution is the only truthful answer.
--                        ON DELETE RESTRICT matches licence.organisation_id's
--                        posture (0106): an organisation is closed by STATE, never
--                        deleted, and cascading would destroy billing history.
--
--   bundled_gb           The denominator. STORED rather than derived, for the
--                        reason 0107's header already gives for the organisation
--                        row: the console gauge and the publish guard must read the
--                        same number, and a CLOSED period must keep a truthful
--                        record of what it was allowed at the time.
--
--   overflow_started_at  The pack-priority key. The amended §2.3 says "whoever
--                        overflows first draws first", so the pack shares are a
--                        prefix decomposition ordered by first crossing of the
--                        account's OWN bundle. updated_at moves on every debit and
--                        cannot serve.
--
--   exhausted_at         The grace clock: first crossing of bundle PLUS that
--                        account's share of the pack. It must be a different column
--                        from overflow_started_at, because a pack credit clears one
--                        and must not re-shuffle the other.
--
--   period_end           Symmetry with the organisation row and with the gauge's
--                        return shape. Written on INSERT only.
--
--   consumed_gb          A generated column, and THE EXPRESSION IS COPIED VERBATIM
--                        from organisation_flow_period (0107). Reusing the
--                        identical expression is what stops the two sides drifting
--                        while both tables exist.
--
-- ===========================================================================

alter table public.flow_usage_period
    add column if not exists organisation_id     uuid
        references public.organisation (id) on delete restrict,
    add column if not exists bundled_gb          numeric(12,2) not null default 0,
    add column if not exists overflow_started_at timestamptz,
    add column if not exists exhausted_at        timestamptz,
    add column if not exists period_end          date;

-- consumed_gb is a GENERATED column and cannot be added with `if not exists`
-- semantics that also carry the expression safely on a replay, so it is guarded by
-- catalogue lookup instead. Expression copied verbatim from 0107's
-- organisation_flow_period.consumed_gb.
do $$
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public'
                    and table_name   = 'flow_usage_period'
                    and column_name  = 'consumed_gb') then
    alter table public.flow_usage_period
      add column consumed_gb numeric(18,6)
        generated always as (bytes_used / 1073741824.0) stored;
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_constraint
                  where conname  = 'flow_usage_period_bundled_non_negative'
                    and conrelid = 'public.flow_usage_period'::regclass) then
    alter table public.flow_usage_period
      add constraint flow_usage_period_bundled_non_negative check (bundled_gb >= 0);
  end if;
end $$;

-- The pack helper's hot lookup: "every row this organisation is attributed for, in
-- this period". Partial, because the overwhelming majority of rows are personal.
create index if not exists flow_usage_period_organisation_idx
    on public.flow_usage_period (organisation_id, period_start)
    where organisation_id is not null;

-- Grants are untouched and must stay untouched: RLS on, zero policies, anon and
-- authenticated revoked. Every read goes through an admin-gated SECURITY DEFINER
-- RPC. Restated here because this table is about to hold every account's billing
-- position rather than a bare byte counter.
alter table public.flow_usage_period enable row level security;
revoke all on public.flow_usage_period from anon, authenticated;

-- ===========================================================================
-- (2) THE BACKFILL, AND THE THREE THINGS IT CANNOT DO
--
-- Today _flow_debit writes flow_usage_period for personal publishers and
-- organisation_flow_period for organisation photographers, and NEVER BOTH. So an
-- organisation photographer has no flow_usage_period row at all, and an account
-- that was personal for part of a month and organisation for another part has a row
-- holding only the personal part. Neither is what the per-account meter should say.
--
-- The per-account, per-period truth is exactly reconstructible from the delivery
-- ledger, because stream_blob rows are NEVER deleted: _ttl_shred_expired_blobs sets
-- state = 'shredded' and nulls the wrap, and the row survives. stream_blob.uploaded_by
-- references public.account with no cascade, and nothing hard-deletes an account.
--
--   UPSERT WITH `do update`, NOT `do nothing`. The ledger is ground truth for both
--   cases; `do nothing` would keep a personal-only row and silently lose the
--   organisation half of a mixed month.
--
-- Three honest caveats, stated rather than papered over:
--
--   (a) billed_bytes is 0 for every delivery predating
--       0077_publish_stream_blob_size_bytes.sql. That is truthful — the meter
--       genuinely billed 0 then — and the sum reproduces it rather than inventing a
--       size.
--   (b) organisation_id on a backfilled HISTORICAL row is left NULL. It cannot be
--       reconstructed (see the column note above), and a null-org row draws no pack,
--       which is the conservative direction.
--   (c) A computed sum BELOW an existing bytes_used would mean a debit the delivery
--       ledger cannot explain — a real integrity signal. It is raised as a NOTICE
--       with a count and the maximum delta, and it does NOT abort: this file must
--       not refuse to apply because history is untidy.
-- ===========================================================================

do $$
declare
    v_rows      bigint;
    v_shrink    bigint;
    v_max_delta numeric;
begin
    create temporary table _flow_backfill on commit drop as
    select sb.uploaded_by                            as account_id,
           date_trunc('month', d.delivered_at)::date as period_start,
           sum(d.billed_bytes)::bigint               as bytes_used
      from public.stream_delivery d
      join public.stream_blob sb on sb.id = d.blob_id
     where sb.uploaded_by is not null
     group by 1, 2;

    select count(*), coalesce(max(f.bytes_used - b.bytes_used), 0)
      into v_shrink, v_max_delta
      from _flow_backfill b
      join public.flow_usage_period f
        on f.account_id = b.account_id
       and f.period_start = b.period_start
     where f.bytes_used > b.bytes_used;

    if v_shrink > 0 then
        raise notice '0113: % existing flow_usage_period row(s) hold MORE bytes than the delivery ledger explains (max delta % bytes). Not aborting; the ledger is authoritative and the difference is recorded here.',
            v_shrink, v_max_delta;
    end if;

    insert into public.flow_usage_period
        (account_id, period_start, period_end, bytes_used, updated_at)
    select b.account_id,
           b.period_start,
           (b.period_start + interval '1 month')::date,
           b.bytes_used,
           now()
      from _flow_backfill b
    on conflict (account_id, period_start)
    do update set bytes_used = excluded.bytes_used,
                  period_end = coalesce(public.flow_usage_period.period_end, excluded.period_end),
                  updated_at = now();

    get diagnostics v_rows = row_count;
    raise notice '0113: backfilled % per-account Flow period row(s) from the delivery ledger.', v_rows;
end $$;

-- Every row that pre-dates this migration and was never touched by the backfill
-- still needs a period_end, because the column is new and the reads project it.
update public.flow_usage_period
   set period_end = (period_start + interval '1 month')::date
 where period_end is null;

-- ===========================================================================
-- (3) THE PACK RE-ANCHOR. THIS IS THE SINGLE RISKIEST LINE IN THE FILE.
--
-- _organisation_flow_pack_available subtracts, from the pack balance, the OVERFLOW
-- of every period in [charged_from, current). After this migration that sum is
-- computed over flow_usage_period rows, and every backfilled HISTORICAL row carries
-- bundled_gb = 0 — because the seat that funded it may since have moved and there is
-- no honest way to recover what it was. Left alone, each of those rows would read as
-- pure overflow and could zero out a live pack that a school has actually paid for.
--
-- So this file RE-ANCHORS every existing pack to the current period. The model
-- changed; the pack's drawdown window restarts at the change. That is exactly the
-- settle-and-re-anchor rule credit_organisation_flow_pack already applies on every
-- credit, applied once here for the same reason — it removes the entire class of
-- retroactive-overflow bugs, and it is honest: nobody is charged for history that
-- was accounted under a model that no longer exists.
--
-- balance_gb is NOT touched. Only the window moves. Each affected pack is named in a
-- NOTICE so the act is visible in the apply log rather than buried in this comment.
-- ===========================================================================

do $$
declare
    v_pack   record;
    v_period date := date_trunc('month', now())::date;
    v_count  bigint := 0;
begin
    for v_pack in
        select k.organisation_id, k.balance_gb, k.charged_from
          from public.organisation_flow_pack k
         where k.charged_from <> v_period
         order by k.organisation_id
    loop
        raise notice '0113: re-anchoring Flow pack for organisation % (balance % GB) from % to %; the per-organisation drawdown model it was accumulated under is superseded.',
            v_pack.organisation_id, v_pack.balance_gb, v_pack.charged_from, v_period;
        v_count := v_count + 1;
    end loop;

    update public.organisation_flow_pack
       set charged_from = v_period,
           updated_at   = now()
     where charged_from <> v_period;

    raise notice '0113: % Flow pack(s) re-anchored to %.', v_count, v_period;
end $$;

-- ===========================================================================
-- (4) THE THREE FUNCTIONS THAT LOSE THEIR REFERENT.
--
-- CREATE OR REPLACE cannot change a return type or an argument type, so the drop
-- lives here and the end state lives in supabase/schema/functions/ — the same
-- precedent 0112 records for list_organisation_members. `drop function if exists`
-- resolves nothing and is safe on a from-zero replay where the function has not been
-- created yet.
--
--   get_organisation_flow_pool(uuid)        Every column it returns except pack_*
--                                           and period_* describes an ORGANISATION
--                                           allowance and an ORGANISATION exhaustion
--                                           that no longer exist. Superseded by
--                                           get_organisation_dashboard (the pack and
--                                           period figures) and
--                                           list_organisation_member_rows (each
--                                           photographer's own position). Keeping a
--                                           half-true function is the same live lie
--                                           as leaving organisation_flow_period's
--                                           comment alone.
--   _organisation_flow_bundled_gb(uuid)     "Assigned seats x 200 as ONE organisation
--                                           allowance" is precisely the quantity the
--                                           amendment abolishes. Replaced by
--                                           _flow_bundled_gb(account).
--   _organisation_flow_admits_publish(uuid) Takes an organisation; the pause is now
--                                           per photographer. Replaced by
--                                           _flow_admits_publish(account).
--
-- ORDER MATTERS: get_organisation_flow_pool and _organisation_flow_reconcile_exhaustion
-- both call the two helpers, so the dependents are dropped or replaced first. The
-- reconcile keeps its signature and is replaced by its canonical file after
-- migrations, which is why only the pool function is dropped here.
-- ===========================================================================

drop function if exists public.get_organisation_flow_pool(uuid);
drop function if exists public._organisation_flow_bundled_gb(uuid);
drop function if exists public._organisation_flow_admits_publish(uuid);

-- ===========================================================================
-- (5) COMMENTS. The schema must stop asserting the superseded model.
--
-- organisation_flow_period's current table comment ends: "One photographer can
-- exhaust the pool for the whole organisation; that is the intended shared-pool
-- behaviour." After this wave that is a LIVE LIE sitting in the catalogue.
--
-- THE TABLE, ITS ROWS, ITS CONSTRAINTS AND ITS INDEX ALL STAY. It holds real
-- billing data written by shipped code, and dropping it destroys a financial
-- record. After this migration it has no reader and no writer; retiring it is a
-- separate decision for a later wave, once nothing needs the history.
-- ===========================================================================

comment on table public.organisation_flow_period is
    'SUPERSEDED 2026-08-09 (ADR-0055 §2.3 as amended). A CLOSED HISTORICAL RECORD of the organisation-pooled Flow model that ran from 2026-07-27 to 2026-08-09. No longer read and no longer written by anything: live accounting is per account on public.flow_usage_period, which carries the organisation attribution, the per-photographer bundle and the per-photographer exhaustion stamp. Kept because it holds real billing data written by shipped code; dropping it would destroy a financial record. Retire it in a later wave once nothing needs the history.';
comment on column public.organisation_flow_period.bundled_gb is
    'SUPERSEDED. An ORGANISATION allowance (assigned seats x 200) that no longer exists: the 200 GB follows the ACCOUNT holding the seat. Historical only.';
comment on column public.organisation_flow_period.exhausted_at is
    'SUPERSEDED. ONE exhaustion instant for a whole organisation, which is exactly the property ADR-0055 §2.3''s amendment reverses. Exhaustion is now stamped per photographer on flow_usage_period.exhausted_at. Historical only.';
comment on column public.organisation_flow_period.consumed_gb is
    'SUPERSEDED. Generated from bytes_used, which stopped being written on 2026-08-09. Historical only.';

comment on table public.flow_usage_period is
    'ADR-0042 / ADR-0055 §2.3 (amended 2026-08-09) — the publisher Flow meter, per ACCOUNT per billing period, and since this migration the ONLY live Flow accounting in the system. It carries the bytes delivered, the organisation attributed to fund the overflow (null for a personal publisher), the 200 GB seat bundle those bytes are drawn against, the instant the account first crossed its OWN bundle, and the instant it crossed bundle plus its share of the organisation''s prepaid pack. Deny-all: RLS on with no policies, anon and authenticated revoked; every read goes through an admin-gated SECURITY DEFINER RPC.';
comment on column public.flow_usage_period.organisation_id is
    'ADR-0055 §2.3 (amended) — which organisation''s prepaid pack funds this account''s overflow for this period, or null for a personal publisher. STORED because it cannot be recovered later: remove_organisation_member nulls assignee_id, transfer_licence moves seats, public.licence keeps no history, and _flow_pool_for_publisher''s created_at tie-break flips on revoke-and-reissue. ON DELETE RESTRICT, matching licence.organisation_id: an organisation is closed by state, never deleted, and cascading would destroy billing history. Left NULL on rows backfilled by 0113, where it genuinely cannot be reconstructed.';
comment on column public.flow_usage_period.bundled_gb is
    'ADR-0042 §2.2 — 200 GB per applicable photographer licence held by THIS ACCOUNT, recomputed on every debit and every pack credit. Stored rather than derived so the console and the publish guard read the same number and a closed period keeps a truthful record of what it was allowed at the time.';
comment on column public.flow_usage_period.overflow_started_at is
    'ADR-0055 §2.3 (amended) — when this account first crossed its OWN bundle in this period. The pack-priority key: the organisation''s single global pack is decomposed into disjoint prefix shares ordered by this instant, so "whoever overflows first draws first" is arithmetic rather than a convention. Cleared when a later seat assignment lifts the account back inside its bundle.';
comment on column public.flow_usage_period.exhausted_at is
    'ADR-0042 §2.5 — when this account first crossed its bundle PLUS its share of the organisation''s live pack. The grace window runs from here and only this account''s NEW publishing pauses after it; colleagues are unaffected. Preserved across further debits by coalesce, so the clock runs from the FIRST crossing rather than the most recent delivery, and cleared when the allowance later covers consumption. Stamped only on organisation-attributed rows: a personal publisher is never paused (see _organisation_flow_reconcile_exhaustion).';
comment on column public.flow_usage_period.period_end is
    'The exclusive end of this billing period. Written on INSERT only: a period''s window never changes.';
comment on column public.flow_usage_period.consumed_gb is
    'Generated from bytes_used. Never written directly — the counter is bytes, this is the gigabyte view of it. The expression is copied verbatim from organisation_flow_period.consumed_gb so the two cannot drift while both tables exist.';
