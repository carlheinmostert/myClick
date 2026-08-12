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
--                              _flow_bundled_gb(a) as it stands NOW -- a PRECEDENCE
--                              LADDER and not a sum: 200 GB per PAID photographer
--                              seat, ELSE 200 GB for a signup trial still in its
--                              window, ELSE nothing. Counting licences instead
--                              returns 400 GB for every organisation photographer,
--                              since create_account mints each account a
--                              free_personal photographer licence at signup;
--                              _flow_bundled_gb's header records that measurement)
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
-- "PER PAID PHOTOGRAPHER SEAT" INCLUDES SEATS NOBODY IS SITTING IN. _flow_bundled_gb
-- counts a seat ASSIGNED to a, and also one a OWNS while it is still unassigned --
-- a personal subscription's inventory before it is handed out. Its own header books
-- that arm as pre-existing behaviour it neither introduced nor blesses, and greatest()
-- above now makes whatever it returns permanent for the calendar month. So an
-- organisation photographer who buys a personal multi-seat subscription raises this
-- row's bundle while those seats sit spare, and handing them out, or cancelling,
-- cannot lower it again before the month ends. Measured: 600 GB delivered against a
-- 200 GB seat leaves the organisation 400 GB of recorded overflow; four spare personal
-- seats and one byte take that to nothing, the overflow stamp is cleared, and
-- cancelling the subscription does not put any of it back. Narrowing this floor to
-- GRANTED seats is a change with its own behaviour to argue -- an ordinary personal
-- subscriber's own seat is owner-held and unassigned too, so it would meter them
-- against nothing -- and is recorded here rather than folded in with a comment.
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
--   1. bundled_gb is raised to the account's CURRENT seats when those are worth more
--      than the row already carries, so a seat handed out mid-period raises that
--      person's allowance rather than the row carrying whatever the count was when
--      the period opened. It is NEVER lowered: a seat handed back does not reduce an
--      allowance the period already recorded, because the row also carries a frozen
--      payer and a moving allowance beside a frozen payer re-bills a month the
--      organisation had already bought. That is the monotonic rule, and _flow_debit's
--      header is where it is argued in full.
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
               greatest(f.bundled_gb, public._flow_bundled_gb(f.account_id)) as bundle,
               f.overflow_started_at,
               f.exhausted_at
          from public.flow_usage_period f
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
               d.consumed_gb,
               d.overflow_started_at,
               d.exhausted_at,
               d.bundle + greatest(v_avail - d.funded_before, 0) as allowance
          from ranked d
    )
    update public.flow_usage_period f
       set bundled_gb          = d.bundle,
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
    'ADR-0042 §2.5 / ADR-0055 §2.3 (amended 2026-08-09, corrected 2026-08-12) — internal helper: for one organisation and one period, RAISES EVERY attributed photographer''s own bundle to what their current seats are worth when that is more than the row already carries — never lowers it, because an allowance a period recorded may not be taken back from it — and stamps or clears their own overflow_started_at and exhausted_at. The organisation''s prepaid pack is a single global balance, so it is decomposed into DISJOINT PREFIX SHARES ordered by first overflow — whoever overflows first draws first — which is what stops the same gigabyte being handed to two photographers. Fans out over the whole organisation because one photographer''s debit changes what is left for the others. Stamps only organisation-attributed rows: a personal publisher is never paused. The single definition of "over the allowance"; called by _flow_debit and credit_organisation_flow_pack so they cannot disagree.';

revoke all on function public._organisation_flow_reconcile_exhaustion(uuid, date) from public, anon, authenticated;
