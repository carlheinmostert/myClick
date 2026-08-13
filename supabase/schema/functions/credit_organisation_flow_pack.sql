-- public.credit_organisation_flow_pack
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- credit_organisation_flow_pack(organisation, gb, expires_at)
-- OPERATOR ONLY — granted to NOBODY, reachable with the service role and no
-- other way, exactly like set_organisation_discount and set_salesperson.
--
-- Slice 1 has no payment rail, so there is no self-serve purchase of a Flow
-- Expansion Pack any more than there is a card charge for a seat. What slice 1
-- ships is the honest half: the balance is real, it is drawn down correctly, it
-- expires, and an operator can credit it. Wiring it to a Stripe purchase is the
-- same later slice that wires everything else to Stripe.
--
-- IT IS THE ONLY WRITER OF public.organisation_flow_pack, which is ONE ROW PER
-- ORGANISATION and not one per month. The runway is roughly twelve months; a pack
-- written onto the monthly period row was destroyed at the first calendar-month
-- boundary after it was bought, because the next debit minted a fresh row with a
-- zero balance and a null expiry and nothing carried anything forward. Founder
-- decision D9, 2026-07-28: the pack gets its own row, not a copy seeded forward.
--
-- IT NO LONGER MINTS A PERIOD ROW FOR THE RECONCILE TO STAMP, AND MUST NOT. Until
-- 2026-08-09 it upserted a public.organisation_flow_period row here, purely so the
-- organisation-scoped reconcile had something to update. Under the amended ADR-0055
-- §2.3 exhaustion is stamped per PHOTOGRAPHER, on their own
-- public.flow_usage_period row, and there is no organisation row to open. Minting an
-- empty per-account row for every seat holder would be a write with no meaning —
-- an account that has delivered nothing has consumed nothing and cannot be
-- exhausted — so the reconcile is simply a no-op when the organisation has no
-- attributed rows this period, and the next debit stamps. That is correct: a pack
-- credited before anybody has published changes nobody's state.
--
-- EVERY CREDIT SETTLES THE OLD PACK AND RE-ANCHORS. This is the one piece of
-- arithmetic in the slice that decides how much a school got for its money, so it
-- is written out in full. A credit does three things in one statement:
--
--   balance_gb   becomes what is STILL LIVE on the existing pack, plus what was
--                just bought. "Still live" is v_remainder below — the shared
--                helper's answer for the current period, read BEFORE this
--                statement changes anything.
--   charged_from moves to the current period, ALWAYS.
--   expires_at   is REPLACED rather than accumulated, because a balance has one
--                runway and the newest purchase sets it — ADR-0042's roughly
--                twelve-month runway is on the pack, not on each gigabyte in it.
--
-- Those three together are what make each credit recompute from the truth instead
-- of re-deriving it from a history that is no longer complete. The balance and the
-- anchor have to move as a pair: the anchor is the lower bound of the window
-- _organisation_flow_pack_available sums overflow across, so carrying forward a
-- settled remainder while leaving the anchor behind would subtract that same
-- history a second time.
--
-- WHY CARRYING THE REMAINDER FORWARD IS NOT THE SAME AS ADDING TO THE BALANCE, and
-- the money bug it fixes. An earlier draft added the purchase to balance_gb and
-- held charged_from wherever it was while the runway was live. That is only equal
-- to this when every earlier month's overflow was small enough to be FUNDED by the
-- pack, and there is nothing in the system that keeps it that way: the pause stops
-- only NEW publishes and only seven days after exhaustion, while _flow_debit keeps
-- rolling in delivery bytes for photos that are already published, with no
-- allowance check at all. So a month can overflow far past the pack that funded it,
-- and the helper's subtrahend — the overflow a period INCURRED — is then larger
-- than the headroom that period actually DREW. greatest(..., 0) hides the
-- difference right up until new money is added, at which point the unfunded excess
-- is charged against the new purchase. A school with a 20 GB pack, 30 GB of
-- overflow behind it and another 20 GB bought while the first was still live got
-- 10 GB of headroom for a 20 GB purchase, and the gauge reported the understated
-- figure consistently because the pause and the gauge read the same helper.
-- Settling to the remainder and re-anchoring makes the window start empty on every
-- credit, so over-draw incurred in a period that CLOSED before the credit is never
-- charged against the new purchase.
--
-- THE MONTH THE CREDIT LANDS IN IS NOT FORGIVEN, AND THAT IS THE DECIDED RULE.
-- Founder decision, 2026-07-28: a top-up settles the debt first. The settlement
-- above reaches only closed periods, because the helper's window stops short of the
-- current one; this month's own overflow is subtracted at read time by every caller,
-- off the COMBINED balance, whatever month the pack backing it was bought in. So a
-- school on a 200 GB bundle that has already drawn 230 GB this month against a 20 GB
-- pack and buys another 20 gets an allowance of 240 against 230 consumed: publishing
-- is readmitted and 10 GB of runway is left, not 20, because the 10 GB nothing had
-- funded is paid off out of the new pack before it hands out headroom. That is the
-- same arithmetic as a first pack bought mid-month — case J's 410 GB against a
-- 400 GB bundle leaves 10 GB of a 20 GB pack — and forgiving it here would mean the
-- same consumption was charged or written off according to nothing but which side of
-- a calendar boundary it fell on. Case L4 pins the number; the design's §4.4 carries
-- the copy a school is owed about it, because a 20 GB receipt against a 10 GB gauge
-- reads as a short-change unless somebody says so first.
--
-- AN ALREADY-EXPIRED BALANCE FALLS OUT OF THIS FOR FREE, and is the same rule
-- rather than a second branch. The helper returns zero for a pack past its expiry,
-- so v_remainder is zero and the new balance is exactly what was just bought.
-- Summing a dead balance into a live one would have resurrected it — an
-- organisation whose 20 GB lapsed last month would get 30 GB of spendable
-- allowance the instant an operator credited 10, and
-- _organisation_flow_reconcile_exhaustion would then clear exhausted_at against
-- headroom the school never bought, lifting a pause on a fiction. The anchor move
-- is the mirror image: the overflow the dead pack was bought to cover has already
-- been charged against it, and charging it a second time against the replacement
-- would hand the school less than it just paid for.
--
-- CREDITING TWICE INSIDE ONE MONTH STILL ADDS TWICE, which is what buying two packs
-- means. The helper's window is [charged_from, current), so it excludes the current
-- period's own overflow; a second credit in the same month reads the full live
-- balance as the remainder and adds to it. The current month's overflow is
-- subtracted by the callers, not by the helper, so it is neither counted twice nor
-- forgotten.
--
-- It reconciles exhaustion afterwards through the shared helper, so crediting a
-- pack lifts every paused photographer the new headroom reaches back out of pause
-- in the same call. That is the whole point of being able to buy one. Since
-- 2026-08-09 the pack is a SINGLE GLOBAL BALANCE decomposed into prefix shares by
-- first overflow, so a credit can readmit one photographer and not another — the
-- reconcile decides, and it is the only thing that does.
-- ---------------------------------------------------------------------------
create or replace function public.credit_organisation_flow_pack(
    p_organisation_id uuid,
    p_gb              numeric,
    p_expires_at      timestamptz default (now() + interval '365 days')
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_period    date := date_trunc('month', now())::date;
    v_remainder numeric;
begin
    if p_gb is null or p_gb <= 0 then
        raise exception 'credit_organisation_flow_pack: gb must be > 0';
    end if;
    if not exists (select 1 from public.organisation o where o.id = p_organisation_id) then
        raise exception 'credit_organisation_flow_pack: organisation % does not exist', p_organisation_id;
    end if;

    -- WHAT IS STILL LIVE ON THE EXISTING PACK, read before this credit rewrites
    -- it. The shared helper answers with the balance on the row less the overflow
    -- of every period from the current anchor up to (not including) this one,
    -- floored at zero. It is zero when there is no pack row, zero once the runway
    -- has lapsed, and zero when earlier months have already spent the balance —
    -- including when they overflowed past it, in which case the floor is the right
    -- answer and none of that unfunded excess is carried into the new balance.
    v_remainder := public._organisation_flow_pack_available(p_organisation_id, v_period);

    -- The pack itself: one row per organisation, outliving every period row.
    -- Note the do-update has no branch on expiry any more. It does not need one:
    -- v_remainder is already zero for a lapsed pack, so the live case and the
    -- expired case are the same statement, and charged_from re-anchors either way.
    insert into public.organisation_flow_pack
        (organisation_id, balance_gb, expires_at, charged_from, credited_at, updated_at)
    values
        (p_organisation_id, p_gb, p_expires_at, v_period, now(), now())
    on conflict (organisation_id)
    do update set balance_gb   = v_remainder + excluded.balance_gb,
                  charged_from = excluded.charged_from,
                  expires_at   = excluded.expires_at,
                  credited_at  = now(),
                  updated_at   = now();

    -- Lift every attributed photographer back out of pause that the new headroom
    -- covers. No row is minted first: see the header — exhaustion now lives on each
    -- photographer's own period row, and an account that has delivered nothing this
    -- month has no row, no consumption and nothing to clear.
    perform public._organisation_flow_reconcile_exhaustion(p_organisation_id, v_period);

    perform public._audit_append(
        null, 'organisation.flow_pack_credited', 'organisation', p_organisation_id,
        jsonb_build_object('gb', p_gb, 'expires_at', p_expires_at)
    );
end;
$$;

comment on function public.credit_organisation_flow_pack(uuid, numeric, timestamptz) is
    'ADR-0042 / ADR-0055 — operator credits a prepaid Flow Expansion Pack to an organisation. The only writer of organisation_flow_pack, which is one row per ORGANISATION and not per period, so the twelve-month runway survives every calendar-month boundary. Every credit settles: the new balance is what was STILL LIVE on the old pack plus what was just bought, and charged_from re-anchors to the current period, so a lapsed balance is never resurrected and over-draw from a period that CLOSED before the credit is never charged against the new purchase. The credit''s own period is deliberately outside that settlement: a top-up settles what the current month has already over-spent before it adds headroom. Replaces the runway; lifts a paused pool back out of pause. Granted to nobody; service role only.';

revoke all on function public.credit_organisation_flow_pack(uuid, numeric, timestamptz) from public, anon, authenticated;
