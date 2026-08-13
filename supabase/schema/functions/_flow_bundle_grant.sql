-- public._flow_bundle_grant
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _flow_bundle_grant(account, period_start) -> (bundled_gb, funding_licence_id)
--
-- THE WHOLE LADDER, ONE DEFINITION. It answers, for one account and one calendar
-- month: how much Flow allowance is a photographer licence still able to grant this
-- account, and WHICH licence would be granting it. _flow_bundled_gb is a one-line
-- wrapper over it, so "which photographer licence applies to this account" keeps a
-- single definition rather than two that can drift.
--
-- THE RULE, IN ONE SENTENCE (founder decision 2026-08-12, the second correction of
-- that day; ADR-0055 §2.3):
--
--     A photographer licence funds 200 GB per calendar month, IN TOTAL, however many
--     accounts hold it that month. An account's allowance for a month is the largest
--     REMAINING SHARE of any one photographer licence applicable to it, where a
--     licence's remaining share is 200 GB less what that licence has already granted
--     to OTHER accounts in that month.
--
-- Said about the LICENCE rather than about the person, one sentence covers every case
-- in the system. It is the organisation-seat rule the founder decided. It is trivially
-- true of the signup trial, which licence_one_free_personal_per_owner plus
-- assignee_id = owner_id means can only ever be held by the account that owns it, so
-- its remaining share is always the whole 200. And it is ADR-0042 §2.7's household
-- rule -- one licence, 200 GB, up to six people -- one level down, so the seat rule
-- and the family rule stop being two rules. It is also what ADR-0042 §2.2 said in the
-- first place: the 200 GB is bundled with THE LICENCE, never with the person.
--
-- WHAT IT REPLACES, AND WHY THAT WAS WRONG. Until 2026-08-12 the allowance was
-- attached to the ACCOUNT: the monotonic floor added that morning raised a period's
-- recorded allowance to whatever the account's current licences were worth, so one
-- seat handed round three photographers inside a month funded 200 GB on each of the
-- three -- 600 GB of allowance off a seat worth 200, measured, with the school's
-- 500 GB prepaid pack falling only to 350. The floor itself was right and is kept
-- untouched; its UNIT was wrong. This function is the unit, corrected.
--
-- NO SECOND ACCUMULATOR, AND THAT IS STRUCTURAL RATHER THAN ASSERTED. ADR-0042 §4 and
-- ADR-0055 §2.3 refuse a second ledger on a named hazard: a retry could double-apply
-- it or leave it stale. Neither is reachable here.
--   * Nothing is incremented or decremented by a delivery. flow_usage_period.
--     funding_licence_id is a LABEL written once; writing the same label twice is a
--     no-op, so a retry cannot double-apply it.
--   * Nothing can go stale, because no total is stored. A licence's spend IS the rows,
--     recomputed from them at every read.
--   * The quantity summed already exists and is already governed: bundled_gb has
--     exactly two writers and a monotonic floor since 0121. This adds a foreign key
--     BESIDE that number, not another number.
-- It is the same shape _organisation_flow_pack_available already uses for the prepaid
-- pack, and which that file's own header defends. There is still exactly ONE
-- accumulator in this design: bytes_used.
--
-- THE REMAINDER IS KEYED ON A LICENCE ID, SO A RE-MINTED SEAT IS A NEW SEAT, AND THE
-- SIZE OF THAT IS 200 GB PER RESIZE CYCLE RATHER THAN 400 GB ONCE. flow_usage_period.
-- funding_licence_id's comment (migration 0122) records this hazard, and records it as
-- "400 GB off one seat in one calendar month" because that is the two-cycle instance it
-- measured. It is not a bound. sync_organisation_subscription DELETES a surplus spare
-- seat on a downsize and MINTS a licence with a fresh id on the upsize, and the new id
-- has granted nothing this month, so each cycle offers a full 200 GB again. Measured
-- 2026-08-12 on a from-zero database, four downsize/upsize cycles with the school never
-- holding more than ONE photographer seat at any instant: 800.00 GB of allowance
-- granted inside the organisation, across 4 distinct funding licences, with 1 licence
-- row left on the books. It scales linearly with cycles and has no ceiling.
--
-- IT IS NOT CLOSED HERE, and 0122 says why: the only mechanical close is ON DELETE
-- RESTRICT on the label, which shuts it by refusing the downsize outright with an
-- opaque 23503 for any seat that has funded a month. Whether a re-bought seat is the
-- same seat is a PRICING question for the founder rather than a defect fix. The
-- correction recorded here is to the MAGNITUDE, because a founder shown "400 GB once"
-- is answering a different question from a founder shown "200 GB per resize, unbounded",
-- and 0122 is an applied migration that must not be edited in place.
--
-- THE SUM EXCLUDES THE ACCOUNT'S OWN ROW, AND THAT IS NOT COSMETIC. Three separate
-- things depend on it:
--   1. IDEMPOTENCE UNDER THE RECONCILE. _organisation_flow_reconcile_exhaustion
--      re-runs greatest(f.bundled_gb, this function's answer) over every attributed
--      row on every fan-out. Counting the account's own grant would collapse the live
--      figure to 0 on every subsequent run, leaving the row held up ONLY by the
--      greatest() floor. Correct by accident is not correct.
--   2. A SEAT REVOKED AND RE-ASSIGNED TO THE SAME PERSON INSIDE ONE MONTH DOES NOT
--      RE-FUND, and needs no special case to say so: "granted to OTHER accounts" has
--      not changed, so the licence offers the same 200 GB to the same person who
--      already holds it -- the same number on the same row. No revocation event is
--      recorded anywhere, and nothing has to remember that this seat already funded
--      this person. That ABSENCE is what keeps the rule inside one accumulator.
--   3. The two writers of bundled_gb agree on what the number means.
--
-- greatest OVER THE ARMS, NOT A STRICT PRECEDENCE LADDER, and the change is
-- load-bearing. The old ladder was "a paid seat wins outright, else the trial". Under
-- the seat rule that becomes perverse: a photographer whose signup trial is open has
-- 200 GB with NO SEAT AT ALL, and handing them a seat whose month is already funded
-- would drop them to nothing. A SEAT MUST NEVER LEAVE SOMEBODY WORSE OFF THAN NO
-- SEAT. A maximum fixes it and preserves the ladder's original purpose exactly: the
-- point of the ladder was to stop trial + seat SUMMING to 400 GB (create_account mints
-- every account a free_personal photographer licence, so every organisation
-- photographer holds two photographer licences), and a maximum still cannot exceed
-- 200.
--
-- THE TIE-BREAK GOES TO THE PAID SEAT, and that is money rather than taste. With a
-- fresh seat and an open trial both worth 200, binding to the trial would leave the
-- seat looking unspent and free to fund a second holder in the same month. In the
-- beta, where every account has a live trial, that tie is the COMMON case.
--
-- THE MULTI-LICENCE SUM IS CAPPED AT ONE LICENCE. _flow_bundled_gb's owner arm used to
-- SUM over owned-and-unassigned paid photographer licences -- a personal
-- subscription's inventory before its seats are handed out. Under the seat rule that
-- sum is actively contradictory: buy five seats, keep them unassigned, and you collect
-- 1000 GB of your own allowance; hand them out, and either each new holder gets a
-- fresh 200 (the seats fund 2000 GB) or each gets nothing (you personally consumed
-- five seats' funding as inventory). Either way "a seat funds 200 GB" is false.
-- Counting inventory IS the abuse the founder decision is about, one level down. It is
-- also what makes a SINGLE funding_licence_id column sufficient instead of an array or
-- a child table -- and a child table is where "second ledger" becomes a fair
-- accusation. 0119's partial unique index already caps the ASSIGNED arm at one; the
-- owner arm was the only remaining route above 200. An ordinary personal subscriber's
-- single owner-held unassigned seat still funds them the full 200, so the objection
-- _organisation_flow_reconcile_exhaustion's header recorded against narrowing this
-- ("it would meter them against nothing") does not apply.
--
-- IT TAKES A PERIOD RATHER THAN ASSUMING THE CURRENT MONTH, AND THE PERIOD SCOPES THE
-- REMAINDER SUM AND NOTHING ELSE. All three callers already have one: _flow_debit
-- computes v_period, the reconcile is handed p_period_start, and _flow_bundled_gb (the
-- wrapper) takes one from list_organisation_member_rows. date_trunc('month', now())
-- inside the sum would work today and would be a trap the moment anything reconciles a
-- closed period, so the sum keys on p_period_start. Without that predicate a seat is
-- spent FOREVER after its first month and every later holder is metered against zero;
-- it was asserted by nothing until 0113 case 24.
--
-- WHAT THE PERIOD DOES NOT SCOPE, STATED BECAUSE THIS PARAGRAPH USED TO IMPLY IT DID.
-- The three licence arms are evaluated against public.licence AS IT STANDS NOW, not as
-- it stood during p_period_start, and the trial arm says so out loud in `> now()`.
-- Measured 2026-08-12: a signup trial open for every day of the previous month returns
-- 0 GB when this function is asked for that period from the following one. That is a
-- LIMIT rather than an oversight -- public.licence keeps no history, which is the whole
-- reason flow_usage_period.organisation_id has to be stamped at all (see _flow_debit's
-- header), so no arm here CAN be made period-relative for a closed month. Making the
-- trial arm alone period-relative would be worse than leaving it: the answer would then
-- mix last month's trial with this instant's seats, and it grants MORE (a trial that
-- lapsed on the 5th would fund the whole month), which is a money change and not a
-- correction.
--
-- IT IS LATENT TODAY AND IS NOT LOAD-BEARING. Both callers pass the CURRENT period, and
-- the monotonic floor in both writers means a too-small answer can only decline to
-- raise an allowance -- never lower one -- so the error can only run in the direction
-- that takes nothing from anybody. Anything that later reconciles a CLOSED period must
-- read the allowance the row already recorded rather than call this function for it.
--
-- IT ALWAYS RETURNS EXACTLY ONE ROW, including for an account with no photographer
-- licence at all -- hence the LEFT JOIN onto a one-row anchor rather than a bare
-- `limit 1`. A set-returning function that yields ZERO rows would make the reconcile's
-- LATERAL drop the row it was reconciling, which is a silent loss of a period.
--
-- THE greatest(..., 0) FLOOR ON THE REMAINDER IS NOT DECORATION, AND THE STATE THAT
-- MAKES IT BIND IS ONE THIS DESIGN ALREADY NAMES. No ordinary sequence can push one
-- licence past 200 GB of grants, because a grant is all-or-nothing of what is left.
-- But _flow_debit's header records a race -- this function reads the meter table
-- before that upsert writes it, so a departing holder's first debit of the month and
-- the new holder's, landing at the same instant, can each be granted the seat's whole
-- 200 GB. One licence then carries 400 GB across two accounts and the next holder's
-- remainder is 200 - 400. A NEGATIVE allowance is not a smaller allowance: it reaches
-- list_organisation_member_rows as a denominator, and the console's own floor would be
-- the only thing between an administrator and "10 GB of their own -200 GB". 0113 case
-- 25 writes that post-race state directly and asserts the answer is 0.
--
-- funding_licence_id IS NULL EXACTLY WHEN bundled_gb IS 0, and that equivalence is
-- what makes _flow_debit's write-once freeze provably lossless. Without it a row could
-- bind its funder at a grant of ZERO, freeze there, and then have a LATER 0 -> 200 rise
-- land with the wrong licence named -- while the licence that actually funded it looked
-- unspent and re-funded somebody else. That is a 200 GB leak closed by one `case`.
--
-- Internal: no client EXECUTE. The console reaches these figures through
-- list_organisation_member_rows, which is admin-gated.
-- ---------------------------------------------------------------------------
create or replace function public._flow_bundle_grant(
    p_account      uuid,
    p_period_start date
)
returns table (bundled_gb numeric, funding_licence_id uuid)
language sql
stable
security definer
set search_path = ''
as $$
    with candidate as (
        -- Every photographer licence applicable to this account, with what it is
        -- still able to grant THEM this month.
        select l.id         as licence_id,
               l.kind       as kind,
               l.created_at as created_at,
               greatest(
                   200::numeric - coalesce((
                       select sum(f.bundled_gb)
                         from public.flow_usage_period f
                        where f.funding_licence_id = l.id
                          and f.period_start       = p_period_start
                          and f.account_id        <> p_account
                   ), 0),
                   0) as value
          from public.licence l
         where l.product = 'photographer'
           and (
                 -- The assigned paid arm. 0119's partial unique index caps this at
                 -- one row.
                 (l.kind = 'paid' and l.assignee_id = p_account)
                 -- The owner-held, still-unassigned paid arm: a personal
                 -- subscription's inventory. Capped at one by the `limit 1` below,
                 -- which is the change of 2026-08-12 argued in the header.
              or (l.kind = 'paid' and l.owner_id = p_account and l.assignee_id is null)
                 -- The signup trial, while its window is open and nothing after.
              or (l.kind = 'free_personal'
                  and l.owner_id = p_account
                  and l.created_at + public._signup_trial_window() > now())
           )
    ),
    best as (
        select c.licence_id, c.value
          from candidate c
         -- Largest remaining share wins; a tie goes to the PAID licence so a fresh
         -- seat is spent before an open trial and cannot be left looking unspent;
         -- then oldest, then id, so the answer is deterministic on a fixture whose
         -- rows share a created_at.
         order by c.value desc,
                  (c.kind = 'paid') desc,
                  c.created_at asc,
                  c.licence_id asc
         limit 1
    )
    select coalesce(b.value, 0::numeric)                                     as bundled_gb,
           case when coalesce(b.value, 0::numeric) > 0 then b.licence_id end as funding_licence_id
      from (select 1) anchor
      left join best b on true;
$$;

comment on function public._flow_bundle_grant(uuid, date) is
    'ADR-0042 §2.2 / ADR-0055 §2.3 (corrected 2026-08-12, second correction) — how much Flow allowance a photographer licence can still grant THIS account in THIS calendar month, and WHICH licence grants it. A PHOTOGRAPHER LICENCE FUNDS 200 GB PER MONTH IN TOTAL, however many accounts hold it: an account''s allowance is the largest remaining share of any one applicable licence, and a licence''s remaining share is 200 GB less what it has already granted to OTHER accounts that month. Reassigning a seat mid-month does not re-fund it — the new holder inherits the remainder, which in practice is nothing, because a grant is all-or-nothing of what is left. The sum EXCLUDES the account''s own row, which is what makes a revoke-and-re-assign to the same person a no-op needing no special case, and what keeps the reconcile idempotent. A MAXIMUM over the arms rather than a precedence ladder, so a spent seat never leaves somebody worse off than no seat at all; ties go to the paid licence so a fresh seat is not left looking unspent beside an open trial. Capped at ONE licence, so owner-held inventory cannot collect an allowance per seat and one funding_licence_id column is sufficient. NO SECOND ACCUMULATOR: nothing is incremented, nothing is stored, and a licence''s spend is recomputed from the period rows that already exist. Returns exactly one row always, and a null licence exactly when the value is zero. Internal: granted to nobody.';

revoke all on function public._flow_bundle_grant(uuid, date) from public, anon, authenticated;
