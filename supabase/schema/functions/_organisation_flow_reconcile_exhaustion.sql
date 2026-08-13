-- public._organisation_flow_reconcile_exhaustion
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_reconcile_exhaustion(organisation, period_start)
--
-- THE ONE PLACE "IS THIS PHOTOGRAPHER OVER THEIR ALLOWANCE" IS DECIDED. Both
-- writers call it — _flow_debit after it has rolled bytes in, and
-- credit_organisation_flow_pack after it has added headroom — so the two can never
-- drift into disagreeing about what counts as exhausted.
--
-- IT KEEPS ITS ORGANISATION-SCOPED SIGNATURE AND BECOMES A FAN-OUT (ADR-0055 §2.3,
-- amended 2026-08-09). It now updates EVERY account row attributed to that
-- organisation for that period, not one row, and it has to: the organisation's
-- prepaid pack is a SINGLE GLOBAL BALANCE with no per-photographer carve-outs, so
-- one photographer's debit changes how much of it is left for everybody else. A
-- per-account signature could not see the other claimants and would hand the same
-- gigabyte out twice.
--
-- THE ARITHMETIC, IN FULL, because this is the part that ships green and is wrong.
-- For organisation O, period P, and each attributed account a:
--
--     consumed(a,P) = bytes_used / 2^30                     -- the generated column
--     bundle(a,P)   = greatest(the bundle the row already carries,
--                              _flow_bundle_grant(a, P) as it stands NOW -- the
--                              largest REMAINING share of any one photographer
--                              licence applicable to a, where a licence's remaining
--                              share is 200 GB less what it has already granted to
--                              OTHER accounts in P. A MAXIMUM over the arms and not a
--                              sum: create_account mints each account a free_personal
--                              photographer licence at signup, so counting licences
--                              returns 400 GB for every organisation photographer;
--                              _flow_bundle_grant's header records that measurement
--                              and the rest of the argument)
--     overflow(a,P) = greatest(consumed - bundle, 0)
--
--     avail(O,P)    = the pack headroom P starts with, from
--                     _organisation_flow_pack_available: the balance on the pack
--                     row less the overflow of every CLOSED period since the last
--                     credit, floored at zero, zero once the runway has lapsed.
--
--     rank a by (overflow_started_at, account_id)   -- whoever overflows first draws first
--     funded_before(a,P) = sum of overflow(b,P) for every b ranked BEFORE a
--     share(a,P)         = greatest(avail(O,P) - funded_before(a,P), 0)
--     allowance(a,P)     = bundle(a,P) + share(a,P)
--     exhausted(a,P)    <=> consumed(a,P) >= allowance(a,P)
--
-- OWNED-BUT-UNASSIGNED SEATS ARE NO LONGER SUMMED (2026-08-12, the second correction
-- of that day). This paragraph used to record a measured harm and leave the fix on the
-- table: _flow_bundled_gb's owner arm SUMMED over paid photographer licences the
-- account owns while they sit spare -- a personal subscription's inventory -- and
-- greatest() above made whatever it returned permanent for the month, so 600 GB
-- delivered against a 200 GB seat left the organisation 400 GB of recorded overflow
-- while four spare personal seats and one byte took that to nothing. The narrowing is
-- now taken, in _flow_bundle_grant, because the seat rule makes the sum actively
-- contradictory rather than merely untidy: counting inventory as allowance is the same
-- abuse the founder decision closes, one level down. The objection recorded here
-- against narrowing -- that an ordinary personal subscriber's own seat is owner-held
-- and unassigned too, so it would meter them against nothing -- does NOT apply to the
-- narrowing that was taken: their single owner-held seat still funds them the full
-- 200 GB. What is gone is only the second and subsequent seat of an unhanded-out
-- multi-seat subscription.
--
-- AND WHAT A LICENCE CAN RAISE THIS ROW BY IS THAT LICENCE'S OWN REMAINDER FOR THE
-- MONTH. A photographer licence funds 200 GB per calendar month in total, however many
-- accounts hold it, so a seat that has already granted its 200 GB to a departed
-- colleague raises nobody else's bundle this month. The monotonic floor is untouched:
-- a recomputed remainder of zero cannot LOWER a row already standing at 200, so an
-- allowance already granted is still never taken back -- the seat's remainder is
-- monotone non-increasing within a month, because it is 200 less the grants already
-- made and no grant is ever unmade, so it cannot oscillate either.
--
-- THIS IS A DISJOINT PREFIX DECOMPOSITION, which is what makes "global, uncapped,
-- first-come" well-defined rather than a slogan: the shares PARTITION the pack, so
-- it can never be handed out twice. The worked case that proves the ordering is
-- load-bearing — a 20 GB pack, A and B each 15 GB over their own 200, A crossed
-- first:
--
--   naive, each sees the whole 20   -> neither is exhausted; 30 GB of overflow
--                                      against a 20 GB pack and NOBODY is paused.
--                                      The pack was handed out twice.
--   order-free symmetric shares      -> both get 5, BOTH are paused, and 10 GB of
--                                      the pack is left unspendable. Strictly
--                                      harsher than the ADR, and it contradicts
--                                      "whoever overflows first draws first"
--                                      verbatim. REJECTED.
--   prefix order (this function)     -> A's share is 20 and A is not exhausted;
--                                      B's share is greatest(20-15,0)=5, so B's
--                                      allowance is 205 against 215 consumed and
--                                      only B is paused. Exactly 20 GB spent.
--
-- WHAT IT WRITES, in one statement, per row:
--
--   1. bundled_gb is raised to what a photographer licence can STILL GRANT this
--      account THIS MONTH when that is worth more than the row already carries, so a
--      seat handed out mid-period raises that person's allowance rather than the row
--      carrying whatever the count was when the period opened. It is NEVER lowered: a
--      seat handed back does not reduce an allowance the period already recorded,
--      because the row also carries a frozen payer and a moving allowance beside a
--      frozen payer re-bills a month the organisation had already bought. That is the
--      monotonic rule, and _flow_debit's header is where it is argued in full.
--   1b. funding_licence_id is written on the SAME coalesce-freeze as _flow_debit's,
--      and this statement carrying it is not optional -- BUT NOT FOR THE REASON THIS
--      COMMENT USED TO GIVE. It said "the UPDATE below writes bundled_gb OUTRIGHT, so
--      a label applied in one writer and not the other is undone by the other", and
--      that mechanism is FALSE for this column. grant_licence_id is
--      coalesce(f.funding_licence_id, g.funding_licence_id) -- the row's OWN label
--      first -- so this statement can never null out a label _flow_debit wrote.
--      Measured 2026-08-12: strip `funding_licence_id = d.grant_licence_id` out of the
--      UPDATE entirely, write a label through _flow_debit, then run this function
--      standalone, and the label is still there. Nothing is undone. (The parallel
--      claim IS true of bundled_gb, which the UPDATE writes outright and which only
--      the greatest() in rows_now keeps monotonic; that is 0121's finding and it does
--      not transfer.)
--
--      THE REAL REASON IS THE OTHER HALF, AND IT IS WHAT CASE 18 ACTUALLY TESTS: this
--      statement is sometimes the writer that RAISES. credit_organisation_flow_pack
--      calls the reconcile and never calls _flow_debit, so on the billing path a grant
--      made here is the FIRST grant the row has ever had. Without the column in this
--      SET that grant is never labelled at all, and the licence that funded it looks
--      unspent and is free to fund a later holder in the same month: a 200 GB leak on
--      the billing path only. Removing this line turns 0113 case 18 red, and its
--      message names the raise rather than an undo.
--   2. overflow_started_at is stamped while the row is over its own bundle and
--      CLEARED when it is not. Both directions matter: a stale stamp would grant
--      pack priority on a crossing that a later seat assignment has undone, which
--      would silently re-order everybody else's shares.
--   3. exhausted_at is stamped while consumption has crossed bundle + share, and
--      cleared when it has not. coalesce() preserves the ORIGINAL instant while it
--      remains exhausted — the grace window runs from the FIRST crossing, not from
--      the most recent delivery — and that is the shipped rule, unchanged.
--
-- ONLY ORGANISATION-ATTRIBUTED ROWS ARE STAMPED, AND THAT IS A SETTLED SCOPE
-- DECISION, not an oversight. The `where f.organisation_id = p_organisation_id`
-- predicate is what makes "personal publishers are unaffected" true at the single
-- place that writes the stamp, so _flow_admits_publish needs no special case at
-- all. Switching the personal pause on would pause the entire existing beta the
-- moment anybody crossed 200 GB, and the amendment's stated scope is the
-- organisation case. Turning it on later is one predicate here plus a founder
-- decision.
--
-- consumed_gb is the POST-DEBIT figure: _flow_debit's upsert is a separate,
-- already-completed statement, and consumed_gb is a stored generated column over
-- bytes_used, so it is recomputed with the row.
--
-- THE PACK HEADROOM COMES FROM _organisation_flow_pack_available, which sums the
-- overflow of periods STRICTLY BEFORE p_period_start. So it never reads the rows
-- this statement is updating, and this UPDATE never has to reason about its own
-- effect on the number it is comparing against.
--
-- Internal: revoked from every client role, granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_reconcile_exhaustion(
    p_organisation_id uuid,
    p_period_start    date
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_avail numeric;
begin
    -- Read once, outside the statement: it is one number for the whole organisation
    -- and calling it per row would make the fan-out quadratic for no gain.
    v_avail := public._organisation_flow_pack_available(p_organisation_id, p_period_start);

    with rows_now as (
        select f.account_id,
               f.consumed_gb,
               -- MONOTONIC. The allowance a period carries may rise and may never
               -- fall (2026-08-12), and this statement is the SECOND of the column's
               -- two writers -- the UPDATE below writes d.bundle outright, so without
               -- the greatest() here credit_organisation_flow_pack would quietly lower
               -- every attributed photographer's stored bundle back to the live figure
               -- and undo the rule on the billing path while it held on the delivery
               -- path. It would also undo it inside _flow_debit, whose own greatest()
               -- runs one statement earlier. See _flow_debit's header for why the rule
               -- exists and what it costs.
               --
               -- g IS A LATERAL AND NOT TWO SCALAR CALLS, so the number and the licence
               -- that justifies it come from ONE evaluation and cannot name different
               -- licences. _flow_bundle_grant always returns exactly one row, so the
               -- cross join can never drop a period row it was reconciling.
               greatest(f.bundled_gb, g.bundled_gb)                       as bundle,
               coalesce(f.funding_licence_id, g.funding_licence_id)       as grant_licence_id,
               f.overflow_started_at,
               f.exhausted_at
          from public.flow_usage_period f
          cross join lateral public._flow_bundle_grant(f.account_id, p_period_start) g
         where f.organisation_id = p_organisation_id
           and f.period_start    = p_period_start
    ),
    ranked as (
        select r.*,
               greatest(r.consumed_gb - r.bundle, 0) as overflow,
               -- The prefix sum. NULLS LAST keeps an account that has not yet
               -- crossed its own bundle behind every account that has: its overflow
               -- is zero, so it contributes nothing either way, but a NULL sorting
               -- first would give it priority it has not earned if it crosses later
               -- in the same statement.
               coalesce(sum(greatest(r.consumed_gb - r.bundle, 0))
                          over (order by r.overflow_started_at asc nulls last, r.account_id
                                rows between unbounded preceding and 1 preceding), 0)
                                                     as funded_before
          from rows_now r
    ),
    decided as (
        select d.account_id,
               d.bundle,
               d.grant_licence_id,
               d.consumed_gb,
               d.overflow_started_at,
               d.exhausted_at,
               d.bundle + greatest(v_avail - d.funded_before, 0) as allowance
          from ranked d
    )
    update public.flow_usage_period f
       set bundled_gb          = d.bundle,
           funding_licence_id  = d.grant_licence_id,
           overflow_started_at = case
               when d.consumed_gb >= d.bundle then coalesce(d.overflow_started_at, now())
               else null
             end,
           exhausted_at        = case
               when d.consumed_gb >= d.allowance then coalesce(d.exhausted_at, now())
               else null
             end,
           updated_at          = now()
      from decided d
     where f.account_id      = d.account_id
       and f.period_start    = p_period_start
       and f.organisation_id = p_organisation_id;
end;
$$;

comment on function public._organisation_flow_reconcile_exhaustion(uuid, date) is
    'ADR-0042 §2.5 / ADR-0055 §2.3 (amended 2026-08-09, corrected 2026-08-12 twice) — internal helper: for one organisation and one period, RAISES EVERY attributed photographer''s own bundle to what a photographer licence can STILL GRANT them THIS MONTH when that is more than the row already carries — never lowers it, because an allowance a period recorded may not be taken back from it — records WHICH licence justified it, on the same write-once freeze the delivery meter uses, and stamps or clears their own overflow_started_at and exhausted_at. A licence funds 200 GB per calendar month in total however many accounts hold it, so a seat that has already granted its 200 GB raises nobody else''s bundle that month; carrying the funder label HERE as well as in _flow_debit is not optional, because credit_organisation_flow_pack calls this function and never calls _flow_debit, so on the billing path THIS statement is the writer that first raises a row''s allowance - and an unlabelled grant leaves the licence that funded it looking unspent and free to fund a later holder the same month. (It is NOT because the label would otherwise be undone: grant_licence_id is coalesce(the row''s own label, the live one), so this statement cannot null out a label _flow_debit wrote - measured. The undo argument is true of bundled_gb, which the UPDATE does write outright, and that is 0121''s finding rather than this one.) The organisation''s prepaid pack is a single global balance, so it is decomposed into DISJOINT PREFIX SHARES ordered by first overflow — whoever overflows first draws first — which is what stops the same gigabyte being handed to two photographers. Fans out over the whole organisation because one photographer''s debit changes what is left for the others. Stamps only organisation-attributed rows: a personal publisher is never paused. The single definition of "over the allowance"; called by _flow_debit and credit_organisation_flow_pack so they cannot disagree.';

revoke all on function public._organisation_flow_reconcile_exhaustion(uuid, date) from public, anon, authenticated;
