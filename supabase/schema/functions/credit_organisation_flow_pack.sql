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
    -- What the pack HELD once this credit settled, read back off the row rather
    -- than re-derived from v_remainder + p_gb, so the audited figure cannot drift
    -- from what the upsert actually wrote.
    v_balance   numeric;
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
                  updated_at   = now()
    returning balance_gb into v_balance;

    -- Lift every attributed photographer back out of pause that the new headroom
    -- covers. No row is minted first: see the header — exhaustion now lives on each
    -- photographer's own period row, and an account that has delivered nothing this
    -- month has no row, no consumption and nothing to clear.
    perform public._organisation_flow_reconcile_exhaustion(p_organisation_id, v_period);

    -- -----------------------------------------------------------------------
    -- ONE LOG, ONE ROW, AND THE HISTORY THIS ROW EXISTS TO BE.
    --
    -- This used to append TWICE under the same action string: an operator-side
    -- audit_log row carrying gb and expires_at, and an organisation_audit_log
    -- row carrying gb, expires_at AND the settled balance_gb. A41 merged the two
    -- tables (0133), so the pair became two rows in one table for the same
    -- Organisation under the same action — which is precisely what would make
    -- list_organisation_flow_topups report every purchase twice. There is one
    -- row now, and it is the richer of the two.
    --
    -- THE OPERATOR LOSES NOTHING BY THE COLLAPSE. The operator-side row was
    -- never a separate fact; it was the same fact written to the other table
    -- because there were two. The operator reads audit_log directly with the
    -- service role and therefore sees this row at any audience.
    --
    -- WORTH RECORDING WHY THE OPERATOR HALF WAS USELESS TO EVERYONE ELSE: it
    -- passed click_id = NULL, because a Flow pack belongs to an ORGANISATION and
    -- there is no Click it happened in, and fetch_audit_log filters
    -- `where a.click_id = p_click_id` — NULL is never equal to anything, so every
    -- organisation.flow_pack_credited row ever written was unreachable by every
    -- client. Not withheld: unreachable. That accident is exactly the reason A41
    -- gave audience an explicit column rather than leaving reach to fall out of
    -- a null comparison.
    -- -----------------------------------------------------------------------
    -- -----------------------------------------------------------------------
    -- THE ORGANISATION-VISIBLE ROW, AND WHY IT CARRIES EXACTLY THESE THREE FACTS.
    --
    -- organisation_flow_pack is ONE ROW PER ORGANISATION and every credit
    -- overwrites expires_at, so the pack row itself cannot answer "what did we
    -- buy, and when". This log is the only place that history can live — which
    -- is what the Licences page design's top-up history table (§4.3) is built
    -- on, and its §9 names this exact gap as the reason the section had no home.
    --
    --   gb          what was bought. The design's Size column, and the input the
    --               Paid column is computed from.
    --   expires_at  the runway THIS credit set. The design's "Runway ran to"
    --               column, and the reason the history is worth keeping at all,
    --               since the next credit replaces it on the pack row.
    --   balance_gb  what the pack held once this credit settled. It answers the
    --               question §4.4 warns the copy has to answer first: a school
    --               that tops up against a month it has already over-drawn sees
    --               the gauge move by less than the receipt, and this is the
    --               number that explains it rather than leaving it as a
    --               short-change.
    --
    -- PRICE IS NOT STORED, AND MUST NOT BE. Pack pricing is flat and strictly
    -- proportional at R0.50/GB with no volume discount (ADR-0042 §2.6), so the
    -- design's Paid column is exactly gb x 0.50 and storing it would be a second
    -- copy of a number already present. That is NOT the same as the quoted ORDER
    -- price in the design's §5, which must be stored precisely because a
    -- negotiated discount makes it non-derivable.
    --
    -- INVOICE IS NULL, AND STAYS NULL ON THIS ROW. _audit_append takes
    -- invoice_number at INSERT and there is deliberately no updater — the log is
    -- append-only. There is no payment rail in this slice, so no invoice exists
    -- at credit time; when one does, it arrives on a LATER row rather than being
    -- back-filled onto this one.
    --
    -- NO PERSON APPEARS IN detail, so the helper's no-invitee-emails rule
    -- (ADR-0057) has nothing to bite on here. A pack credit is a quantity, a
    -- date and a balance; none of it is erasable.
    --
    -- A NULL ACTOR IS CORRECT HERE, NOT MISSING. The helper stamps
    -- actor_id = auth.uid(). This function is granted to nobody and is reachable
    -- only with the service role, which has no auth.uid(), so an operator credit
    -- lands with a null actor. audit_log.actor_id is nullable,
    -- list_organisation_audit_log does not filter on it, and the console falls
    -- through to "Unknown" rather than a blank or a crash. What that cell OUGHT
    -- to say for a myClick operator is a console question, not a schema one.
    -- -----------------------------------------------------------------------
    perform public._audit_append(
        null, 'organisation.flow_pack_credited', 'organisation', p_organisation_id,
        jsonb_build_object('gb', p_gb, 'expires_at', p_expires_at, 'balance_gb', v_balance),
        p_audience => 'organisation', p_organisation_id => p_organisation_id
    );
end;
$$;

comment on function public.credit_organisation_flow_pack(uuid, numeric, timestamptz) is
    'ADR-0042 / ADR-0055 — operator credits a prepaid Flow Expansion Pack to an organisation. The only writer of organisation_flow_pack, which is one row per ORGANISATION and not per period, so the twelve-month runway survives every calendar-month boundary. Every credit settles: the new balance is what was STILL LIVE on the old pack plus what was just bought, and charged_from re-anchors to the current period, so a lapsed balance is never resurrected and over-draw from a period that CLOSED before the credit is never charged against the new purchase. The credit''s own period is deliberately outside that settlement: a top-up settles what the current month has already over-spent before it adds headroom. Replaces the runway; lifts a paused pool back out of pause. Audited ONCE under organisation.flow_pack_credited, at audience organisation, carrying gb, expires_at and the settled balance_gb — the row that makes the credit visible to a Seat-Admin and the only history the Licences page top-up table can be built from, since the pack row keeps one expiry and every credit overwrites it. It wrote that fact to TWO logs until A41 (0133) merged them; the operator half is not lost, because the operator reads audit_log directly and this row carries strictly more than the half it replaces. Price is deliberately absent: pack pricing is flat R0.50/GB (ADR-0042 section 2.6), so Paid is exactly gb x 0.50. Granted to nobody; service role only, which is why an operator credit carries a null actor.';

revoke all on function public.credit_organisation_flow_pack(uuid, numeric, timestamptz) from public, anon, authenticated;
