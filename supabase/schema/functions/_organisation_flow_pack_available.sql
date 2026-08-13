-- public._organisation_flow_pack_available
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_pack_available(organisation, period_start) -> gigabytes
--
-- THE ONE PLACE THE PREPAID PACK IS TURNED INTO A NUMBER. Every caller goes
-- through it — _organisation_flow_reconcile_exhaustion when it decides whether a
-- period is over its allowance, get_organisation_flow_pool when it renders the
-- gauge, and credit_organisation_flow_pack when it works out what is still live
-- before it settles the balance — so the pause, the screen and the top-up can never
-- disagree about how much pack is left.
--
-- WHY IT TAKES A PERIOD AND NOT JUST AN ORGANISATION. The pack lives on its own
-- per-organisation row because its runway is roughly twelve months (ADR-0042) and
-- a pack kept on the monthly period row was destroyed at every calendar-month
-- boundary. But a balance that spans months has to be spent down across them too,
-- or a school would get its whole pack back every month. So what a given period
-- may draw on is the balance ON THE ROW, less the overflow that EARLIER periods in
-- the charged range ran up against it:
--
--     available(P) = greatest(balance_gb - sum(overflow of periods in
--                             [charged_from, P)), 0)
--
-- where a period's overflow is greatest(consumed_gb - bundled_gb, 0) — the same
-- expression the within-period arithmetic uses. No delivery ever decrements
-- balance_gb, so there is still exactly ONE accumulator in this design (bytes_used
-- on the period rows) and no second ledger that a retry could double-apply or
-- leave stale.
--
-- THE SUM NOW SPANS ACCOUNTS AS WELL AS PERIODS (ADR-0055 §2.3, amended
-- 2026-08-09). A period's overflow used to be one organisation row's
-- greatest(consumed - bundled, 0); it is now the SUM of that same expression over
-- every account row attributed to the organisation in that period. It needs no
-- ordering, because a CLOSED period's overflow is subtracted wholesale — ordering
-- decides who draws first WITHIN a period, and that is
-- _organisation_flow_reconcile_exhaustion's job, over the current period only.
--
-- AND THE PER-ACCOUNT SHAPE IS NOT MERELY EQUIVALENT — IT IS THE ONLY CORRECT ONE.
-- Sum(consumed) - Sum(bundled) is NOT Sum(greatest(consumed - bundled, 0)). Two
-- seats, a 400 GB organisation total, photographer A delivering 350 and B
-- delivering 50: the old organisation row reported greatest(400-400,0) = 0 and the
-- pack was never touched, while the truth under the amendment is A over by 150 and
-- B under by 150, so the organisation drew 150 GB of pack. The organisation row
-- structurally offset a heavy photographer's overflow against an idle colleague's
-- unused allowance, which IS the cross-subsidy the amendment exists to remove.
--
-- THE SUBTRAHEND IS OVERFLOW INCURRED, NOT OVERFLOW FUNDED, AND THAT IS ONLY SAFE
-- BECAUSE OF WHERE THE WINDOW STARTS. A month can overflow further than the pack
-- that was funding it — the publishing pause stops only NEW publishes and only
-- seven days after exhaustion, while _flow_debit keeps rolling in delivery bytes
-- for already-published photos with no allowance check — so this sum can exceed
-- balance_gb. When it does, greatest(..., 0) returns zero, which is the true
-- answer: the pack is spent and this period may draw nothing. The excess is not
-- carried anywhere, and it must not be, because it was never funded by anybody.
--
-- What stops a CLOSED period's excess resurfacing against a LATER purchase is that
-- credit_organisation_flow_pack settles on every credit: it writes balance_gb to
-- this helper's own answer plus the gigabytes just bought, and moves charged_from
-- to the current period. So the window [charged_from, P) only ever spans periods
-- since the most recent purchase, and the balance it is measured against is the
-- money that was actually still live when that purchase was made. Held the other
-- way — adding the purchase to the old balance and leaving the anchor behind — the
-- unfunded excess would be subtracted from the new money too, and a school that
-- bought a second pack would receive less headroom than it paid for. That is the
-- money bug this shape exists to prevent, and case L3 asserts it.
--
-- The summed range deliberately EXCLUDES P itself: this is the headroom the period
-- starts with, and the caller subtracts P's own overflow from it. Including P
-- would subtract that overflow twice. That exclusion is also why P's own over-draw
-- is charged against a pack bought DURING P rather than written off — a top-up
-- settles what this month has already over-spent before it adds headroom, which is
-- the decided rule (see credit_organisation_flow_pack) and is pinned by case L4.
-- It also excludes everything before charged_from, and that is right in both cases
-- the anchor can be in: on a FIRST
-- credit the overflow behind it happened before any pack existed and was never
-- funded by one, and on a LATER credit it was already settled against the remainder
-- that credit carried forward. Charging it again would charge it twice.
--
-- AN EXPIRED PACK RETURNS ZERO, not its balance — 'a pack past expires_at
-- contributes nothing to the allowance' is enforced here, once, for every reader.
-- A NULL expires_at means no runway was set and the balance never lapses.
-- AN ORGANISATION WITH NO PACK ROW RETURNS 0 rather than NULL: no pack is zero
-- headroom, and a NULL would silently null out the allowance sum at every call
-- site.
--
-- Internal: no client EXECUTE. The portal reaches it through
-- get_organisation_flow_pool, which is admin-gated.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_pack_available(
    p_organisation_id uuid,
    p_period_start    date
)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce((
        select case
                 when k.expires_at is not null and k.expires_at <= now() then 0::numeric
                 else greatest(
                        k.balance_gb - coalesce((
                            select sum(greatest(f.consumed_gb - f.bundled_gb, 0))
                              from public.flow_usage_period f
                             where f.organisation_id = k.organisation_id
                               and f.period_start >= k.charged_from
                               and f.period_start <  p_period_start
                        ), 0),
                        0)
               end
          from public.organisation_flow_pack k
         where k.organisation_id = p_organisation_id
    ), 0);
$$;

comment on function public._organisation_flow_pack_available(uuid, date) is
    'ADR-0042 / ADR-0055 §2.3 (amended 2026-08-09) — the prepaid Flow Expansion Pack headroom one period may draw on: the balance on the pack row, less the overflow every ATTRIBUTED PHOTOGRAPHER ran up in the periods since it was last credited, floored at zero, or zero once the runway has expired. Each photographer''s overflow is measured against their OWN 200 GB, so an idle colleague''s unused allowance can no longer offset a heavy one''s over-draw. The single definition of "how much pack is left", shared by the exhaustion reconcile, the console dashboard and the credit that settles the balance, so the pause and the screen cannot disagree.';

revoke all on function public._organisation_flow_pack_available(uuid, date) from public, anon, authenticated;
