-- 0122_a_seat_funds_two_hundred_gigabytes_per_month.sql
--
-- ADR-0055 §2.3, CORRECTED AGAIN 2026-08-12 BY FOUNDER DECISION: THE SEAT FUNDS THE
-- MONTH, NOT THE HOLDER.
--
-- WHAT WAS WRONG. 0121 recorded a monotonic floor on flow_usage_period.bundled_gb -- an
-- allowance a period recorded may rise and may never fall -- which fixed a real
-- re-charging bug (one byte after a revocation re-billed a school for the whole month;
-- a 500 GB pack fell to 350 GB). The floor stays. But in fixing that, it attached the
-- 200 GB of ADR-0042 §2.2 to every PERSON who held a seat during a month rather than to
-- the seat. Measured on a from-zero database: one organisation seat passed to three
-- photographers who each published 250 GB funded 200 GB against EACH of the three --
-- 600 GB of allowance off a seat worth 200 -- and left the school's 500 GB prepaid pack
-- at 350. The bug that floor had just replaced billed the same fixture at 550 GB and
-- drained the pack to nothing. Neither was right.
--
-- THE RULE NOW. A PHOTOGRAPHER LICENCE FUNDS 200 GB PER CALENDAR MONTH, IN TOTAL,
-- HOWEVER MANY ACCOUNTS HOLD IT THAT MONTH. An account's allowance for a month is the
-- largest REMAINING share of any one photographer licence applicable to it, where a
-- licence's remaining share is 200 GB less what that licence has already granted to
-- OTHER accounts in that month. Reassigning a seat mid-month does not re-fund it: the
-- new holder inherits the remainder, which in practice is nothing, because a grant is
-- all-or-nothing of what is left at the moment the holder first publishes. Nothing
-- already granted is ever taken back.
--
-- WHY IT NEEDS A MIGRATION AT ALL, given ADR-0050 homes function bodies. Three of the
-- four things below are not function bodies: a column, an index, and object comments,
-- none of which has a canonical file. The fourth is a DROP, which `create or replace`
-- cannot do because the argument list changes.
--
-- NO SECOND ACCUMULATOR (ADR-0042 §4). funding_licence_id stores no quantity. It is a
-- LABEL naming which licence justified the allowance the row already carries, written
-- once and frozen. A licence's spend for a month is recovered by SUMMING bundled_gb
-- over the rows that already exist -- nothing is incremented by a delivery, so a retry
-- cannot double-apply it, and no stored total exists to go stale. It is the same shape
-- _organisation_flow_pack_available already uses for the prepaid pack. There is still
-- exactly ONE accumulator in this design: bytes_used.
--
-- REPLAYABLE FROM ZERO, and it calls no canonical helper (0113's rule): the backfill
-- inlines every predicate it needs, and its WHERE clause is `funding_licence_id is
-- null`, so a second run matches nothing.

-- ---------------------------------------------------------------------------------
-- 1. THE COLUMN.
-- ---------------------------------------------------------------------------------
alter table public.flow_usage_period
    add column if not exists funding_licence_id uuid;

-- ---------------------------------------------------------------------------------
-- 2. THE INDEX. _flow_bundle_grant's hot lookup is "what has THIS licence granted to
--    other accounts in THIS period", which is exactly this key. Partial for the same
--    reason the organisation index is: the overwhelming majority of historical rows
--    carry NULL and can never match.
-- ---------------------------------------------------------------------------------
create index if not exists flow_usage_period_funding_licence_idx
    on public.flow_usage_period (funding_licence_id, period_start)
 where funding_licence_id is not null;

-- ---------------------------------------------------------------------------------
-- 3. THE OLD SIGNATURE GOES. _flow_bundled_gb gains a period argument, and
--    `create or replace` cannot change an argument list -- it would leave the one-arg
--    function standing beside the two-arg one, and the one-arg body reads a rule that
--    no longer exists. Same precedent as 0113's three drops. The canonical file
--    supabase/schema/functions/_flow_bundled_gb.sql creates the new signature at the
--    ADR-0050 re-apply that follows every migration run.
-- ---------------------------------------------------------------------------------
drop function if exists public._flow_bundled_gb(uuid);

-- ---------------------------------------------------------------------------------
-- 4. THE BACKFILL, CURRENT PERIOD ONLY, BEST EFFORT AND HONEST ABOUT IT.
--
--    A row in the deploy month carrying bundled_gb > 0 with a NULL funder would let
--    the licence that funded it look unspent and fund a second holder once. So the
--    current period is resolved from the account's applicable photographer licence as
--    it stands AT APPLY TIME.
--
--    CLOSED PERIODS ARE LEFT NULL DELIBERATELY. Their grants are out of every current
--    sum -- _flow_bundle_grant scopes by period_start -- so they cannot leak, and the
--    licence that funded them frequently no longer exists: revoke_licence nulls
--    assignee_id, transfer_licence moves seats, sync_organisation_subscription deletes
--    surplus spare seats, and public.licence keeps no history. Guessing would write a
--    false record where an absent one is truthful.
--
--    IT IS BEST EFFORT WITHIN THE CURRENT PERIOD TOO, and the notice says how far it
--    got. A row whose funder has since been deleted or reassigned resolves to nothing
--    and stays NULL; that is the conservative direction, since a NULL-funded grant can
--    at worst let one licence fund once more, while a WRONG label would count somebody
--    else's grant against a licence that never made it.
--
--    THE PREDICATES ARE INLINED rather than calling _flow_bundle_grant, because a
--    from-zero replay applies migrations BEFORE the ADR-0050 canonical set and a
--    migration that calls a canonical helper dies at 0122 on an empty function
--    namespace. _signup_trial_window is inlined as its literal for the same reason.
-- ---------------------------------------------------------------------------------
do $$
declare
    v_target integer;
    v_filled integer;
begin
    select count(*) into v_target
      from public.flow_usage_period f
     where f.period_start        = date_trunc('month', now())::date
       and f.bundled_gb          > 0
       and f.funding_licence_id is null;

    with pick as (
        select f.account_id,
               f.period_start,
               (select l.id
                  from public.licence l
                 where l.product = 'photographer'
                   and (
                         (l.kind = 'paid' and l.assignee_id = f.account_id)
                      or (l.kind = 'paid' and l.owner_id = f.account_id
                          and l.assignee_id is null)
                      or (l.kind = 'free_personal' and l.owner_id = f.account_id
                          and l.created_at + interval '30 days' > now())
                   )
                 -- Paid first, then oldest, then id: the same tie-break
                 -- _flow_bundle_grant uses, so a row backfilled here and a row written
                 -- by the next delivery name the same licence.
                 order by (l.kind = 'paid') desc, l.created_at asc, l.id asc
                 limit 1) as licence_id
          from public.flow_usage_period f
         where f.period_start        = date_trunc('month', now())::date
           and f.bundled_gb          > 0
           and f.funding_licence_id is null
    )
    update public.flow_usage_period f
       set funding_licence_id = pick.licence_id
      from pick
     where f.account_id        = pick.account_id
       and f.period_start      = pick.period_start
       and f.funding_licence_id is null
       and pick.licence_id     is not null;

    get diagnostics v_filled = row_count;

    raise notice
        '0122 backfill: % of % current-period rows with an allowance and no funder were resolved; % left null (licence no longer resolvable). Closed periods deliberately untouched.',
        v_filled, v_target, v_target - v_filled;
end $$;

-- ---------------------------------------------------------------------------------
-- 5. THE COMMENTS. bundled_gb's 0121 text became false the moment this shipped, and a
--    stale comment on a money column is the bug class this repo keeps re-shipping.
-- ---------------------------------------------------------------------------------
comment on column public.flow_usage_period.funding_licence_id is
    'ADR-0055 §2.3 (corrected 2026-08-12, second correction) — WHICH photographer licence justified the '
    'allowance this row carries. It stores no quantity. A PHOTOGRAPHER LICENCE FUNDS 200 GB PER CALENDAR '
    'MONTH IN TOTAL, however many accounts hold it, and a licence''s remaining share for a month is read '
    'back by SUMMING bundled_gb over the rows carrying this label — so nothing is incremented by a delivery, '
    'a retry cannot double-apply it, and there is no stored total to go stale. ADR-0042 §4 refuses a second '
    'accumulator and this is a label beside a number rather than a number beside a number; bytes_used '
    'remains the only accumulator. WRITTEN ONCE AND FROZEN, on the same coalesce idiom as organisation_id, '
    'by BOTH writers of bundled_gb (_flow_debit''s upsert and _organisation_flow_reconcile_exhaustion''s '
    'update) — a label applied in one writer is undone by the other, which is 0121''s finding restated for a '
    'second column. NON-NULL EXACTLY WHEN bundled_gb > 0, ON EVERY ROW EITHER WRITER WRITES: '
    '_flow_bundle_grant returns a null licence whenever its value is zero, which is what makes the freeze '
    'lossless. Without it a row could bind at a grant of '
    'zero, freeze there, and have a later 0-to-200 rise land naming the wrong licence while the licence that '
    'actually funded it looked unspent. It is NOT a property of the column across the whole table: 0122''s '
    'backfill leaves closed periods NULL deliberately, and leaves a current-period row NULL where the '
    'licence that funded it can no longer be resolved. Both are pre-0122 history and neither is written by '
    'a writer. NO FOREIGN KEY, DELIBERATELY. Licence rows ARE deleted — '
    'sync_organisation_subscription reclaims and deletes surplus spare seats — so a licence that funded a '
    'month is deletable. ON DELETE SET NULL would clear a label that has already been used and hand the '
    'month back its remaining 200 GB, which is a money leak with no upside. Unreferenced, the label outlives '
    'its referent: nobody can hold a deleted licence, so its remainder is unreachable, and the grant keeps '
    'counting against an id that no longer exists — the conservative direction. WHAT NO ON DELETE CLAUSE '
    'CLOSES, MEASURED RATHER THAN ASSUMED (2026-08-12): a DELETED seat is not the leak, a RE-MINTED one is. '
    'Resizing a subscription down deletes the spare seat and resizing back up mints a licence with a NEW id, '
    'which has granted nothing this month and can fund a second holder in full — one seat, 200 GB to holder '
    'one, the seat handed back, the subscription resized 1 to 0 to 1, and 200 GB again to holder two: 400 GB '
    'off one seat in one calendar month, measured on a from-zero database. ON DELETE RESTRICT would close it '
    'only by refusing the downsize outright, with an opaque 23503, for any seat that has funded a month; '
    'whether a re-bought seat is the same seat is a pricing question for the founder rather than a defect '
    'fix, so it is recorded here and deliberately not taken. This is the OPPOSITE conclusion from organisation_id''s '
    'RESTRICT, and the reason is in that column''s own comment: an organisation is closed by STATE, never '
    'deleted. Licences are not. Left NULL on closed periods by 0122''s backfill, where the licence often no '
    'longer exists and an absent record is truthful where a guess would not be.';

comment on column public.flow_usage_period.bundled_gb is
    'ADR-0042 §2.2 / ADR-0055 §2.3 (corrected 2026-08-12 twice) — THE MOST THIS ACCOUNT WAS ENTITLED TO '
    'DURING THIS PERIOD, raised whenever a photographer licence can still grant them more than the row '
    'already carries and NEVER LOWERED. It is a high-water mark, not a live figure. WHAT A LICENCE CAN GRANT '
    'IS ITS OWN REMAINDER FOR THE MONTH: a photographer licence funds 200 GB per calendar month in total, '
    'however many accounts hold it, so a licence''s remaining share is 200 GB less what it has already '
    'granted to OTHER accounts that month, and funding_licence_id records which licence granted this one. '
    'The 0121 text this replaces read "200 GB per applicable photographer licence they hold", which made the '
    '200 GB a property of every PERSON a seat passed through inside a month: one seat handed round three '
    'photographers funded 600 GB off a seat worth 200 (measured 2026-08-12), and the founder chose the SEAT, '
    'not the holder, as the unit that funds. Both writers apply the floor — _flow_debit''s upsert and '
    '_organisation_flow_reconcile_exhaustion''s update, which are the only two writers there have ever been '
    '— because either one recomputing live undoes the rule for the other. A seat granted mid-month raises '
    'the allowance of the month in progress by whatever of that seat''s own 200 GB is still unspent, which '
    'is what stops a photographer who legitimately gains a seat being metered against nothing; a seat handed '
    'back cannot reduce an allowance the period already recorded, which is what stops one byte after a '
    'revocation re-billing the whole month against the organisation''s prepaid pack. It moves only in the '
    'direction that gives the photographer more room, so nobody is ever paused by an allowance that moved '
    'beneath them (ADR-0042 §2.5). The cost, stated: a second holder of a spent seat is granted NOTHING from '
    'that seat. If their own signup trial is still open they are funded its 200 GB instead, since a seat '
    'must never leave somebody worse off than no seat; only once that has lapsed too are they metered '
    'against nothing and in overflow on their first byte. Two '
    'photographers publishing in one month cost two seats. Stored rather than derived so the console prints '
    'the same allowance the reconcile measured against, and a closed period keeps a truthful record of what '
    'it was allowed at the time. The publish guard does NOT read this column: _flow_admits_publish keys only '
    'on exhausted_at, and reaches this number only through the reconcile that stamps it.';

comment on index public.flow_usage_period_funding_licence_idx is
    'ADR-0055 §2.3 (corrected 2026-08-12) — supports _flow_bundle_grant''s one hot lookup: what a given '
    'photographer licence has already granted to OTHER accounts in a given calendar month. Partial on '
    'funding_licence_id is not null for the same reason the organisation index is partial: every row written '
    'before 0122, and every row whose allowance resolved to zero, carries NULL and can never match.';
