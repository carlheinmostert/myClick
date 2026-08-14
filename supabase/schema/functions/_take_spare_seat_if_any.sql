-- public._take_spare_seat_if_any
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _take_spare_seat_if_any(organisation, product) -> licence id, or NULL
--
-- THE PICK. Every word of _take_spare_seat's header about WHICH seat is chosen and
-- why belongs to this function; what is left there is the raise.
--
-- A28 SPLIT IT OUT FOR ONE REASON: invite_organisation_members_by_email now reserves
-- a seat per address inside the mint, and a batch of forty addresses against twelve
-- spare seats must mint all forty — the twenty-eight with no seat are HELD, not
-- refused, and the batch never rolls back. "No spare" is therefore an ORDINARY
-- ANSWER on that path and an ERROR on the two console controls, and one function
-- cannot be both.
--
-- THE ALTERNATIVE WAS EXCEPTION-DRIVEN CONTROL FLOW and it is banned here for better
-- reasons than taste. Catching _take_spare_seat's raise would mean a plpgsql
-- exception block, which opens a SUBTRANSACTION per address — forty of them in one
-- batch — and it would catch by message text, so the day somebody rewords the
-- no-spare sentence the mint starts swallowing genuine faults. Splitting the pick out
-- is the structural answer: both callers run THIS statement, so there is still
-- exactly one definition of "spare" and exactly one no-spare sentence, which is the
-- whole property 0117 built the shared pick for.
--
-- IT MUST BE CALLED WITH THE ORGANISATION ROW ALREADY LOCKED, and all three callers
-- do that as their first act. This function deliberately does NOT take that lock
-- itself: taking it here would be the second place the slice's lock order is decided,
-- and a helper that quietly acquires a lock its caller thinks it already holds is how
-- an ordering inverts. Lock order for this slice is ORGANISATION, then LICENCE; this
-- is the LICENCE step.
--
-- `for update skip locked` IS DELIBERATE. Two admins handing out the last TWO seats
-- concurrently must each get one, not serialise onto the same row and have one of
-- them fail. skip locked is what makes the INVENTORY the constraint rather than the
-- lock queue.
--
-- CALLING IT TWICE IN ONE TRANSACTION IS SAFE, AND THAT IS NOT ACCIDENTAL — it is
-- what the A28 batch depends on. skip locked skips rows locked by OTHER
-- transactions, so a second call inside the same transaction would happily re-pick
-- the row the first call took. It does not, because the caller WRITES the reservation
-- between the two calls and this pick reads _seat_is_spare, which sees the caller's
-- own uncommitted write and reports that seat as spent. The rule that keeps a batch
-- honest is therefore: reserve the seat before asking for the next one.
--
-- SPARE IS _seat_is_spare, NOT `assignee_id is null` (0117). A seat held for a live
-- invitation is out of the pool and must not be picked, or the seat an admin
-- allocated to an invited colleague is handed to somebody else and the invitee
-- arrives to nothing. A seat whose reservation has LAPSED -- cancelled, expired or
-- redeemed -- is spare again and IS picked, which is the whole point of releasing by
-- predicate.
--
-- THE PICKED SEAT MAY STILL CARRY A DEAD held_for_invitation_id, and clearing it is
-- the CALLER'S job, in the same statement that sets assignee_id or the new
-- reservation. licence_assignee_or_reservation (0117) forbids the two columns being
-- set together, so a caller that forgets gets a constraint violation rather than a
-- wrong answer -- loud, which is the intended failure mode. It is not cleared here
-- because this function writes nothing by design.
--
-- IT ONLY PICKS. It does not assign, does not reserve and writes nothing at all --
-- the caller decides whether the seat ends up with an account (assign_licence /
-- sponsor_stream_seat), held for an invitation, or reserved at mint. Keeping the pick
-- separate from the write is what lets every caller share it without any of them
-- inheriting another's guards.
--
-- A SEAT THAT HAS ALREADY FUNDED ITS MONTH GOES LAST, AND THAT IS MONEY RATHER THAN
-- TASTE (2026-08-12, the second correction of that day; ADR-0055 §2.3). Seats used to
-- be interchangeable and this pick was written when they were: `order by created_at,
-- id` and nothing else. Since the seat rule they are not. A photographer licence funds
-- 200 GB per calendar month IN TOTAL, so a seat whose 200 GB has been granted to
-- somebody already is worth NOTHING to the next person to hold it, while a seat beside
-- it that has granted nobody anything is worth the full 200.
--
-- WITHOUT THE PREFERENCE THE PICK RECYCLES THE SPENT SEAT, DETERMINISTICALLY, AND A
-- SCHOOL LOSES FUNDING IT HAS PAID FOR. sync_organisation_subscription mints a
-- subscription's seats in ONE insert, so every seat of a product shares a created_at
-- to the microsecond and the whole order collapses to `l.id`. The seat this function
-- hands out FIRST is therefore the lowest id -- and the moment it comes back to the
-- pool it is the lowest id among the spares again, so it is handed straight back out.
-- Measured on a from-zero database: a school with THREE seats and THREE photographers,
-- each publishing 250 GB, rotated one at a time through the console's own control,
-- was granted 200.00 GB from ONE funding licence and had its 500 GB pack drawn to
-- ZERO. The same school, same seats, same 750 GB, holding the three seats at the SAME
-- TIME: 600.00 GB granted across three funders, pack left at 350 GB. Two of the three
-- seats granted nothing all month. ADR-0055 §2.3 states the decided rule as "two
-- photographers publishing in one month cost two seats"; the school paid for the
-- second seat and the pick made it worthless.
--
-- IT IS REACHABLE ONLY THROUGH THIS FUNCTION, WHICH IS WHY THE FIX BELONGS HERE.
-- set_organisation_member_licence, set_organisation_invitation_licence and
-- invite_organisation_members_by_email are the only controls the web console has and
-- NONE of them names a seat -- web/console/actions.js sends the person and the
-- product, and the server resolves the seat. assign_licence can name one and is
-- called from iOS. So the console cannot work around the pick, and a preference
-- written into any one caller would have to be written into all three.
--
-- IT IS A PREFERENCE, NOT A FILTER. When every spare seat has already funded its
-- month, one of them is still handed out -- the alternative is refusing to seat a
-- colleague over an allowance, which is a worse answer than seating them at zero, and
-- _flow_bundle_grant's "a seat must never leave somebody worse off than no seat"
-- already covers what they get. The `exists` sorts false first; created_at and id
-- still break the tie exactly as before, so the pick stays deterministic.
--
-- IT IS A NO-OP FOR STREAMING SEATS. Only a photographer licence ever appears in
-- flow_usage_period.funding_licence_id, so the `exists` is false for every streaming
-- seat and the order falls back to what it always was. The predicate is not gated on
-- the product, because gating it would be a second place the set of funding products
-- is decided.
--
-- IT DOES NOT CLOSE THE RE-MINTED SEAT (ADR-0055 §2.3, open). Resizing a subscription
-- down and back up MINTS a licence with a fresh id that has granted nothing, so it
-- sorts FIRST here and is picked in preference to the spent one. That is the correct
-- behaviour for this function given the id it is shown; whether a re-bought seat is
-- the same seat is the pricing question recorded as open for the founder.
-- ---------------------------------------------------------------------------
create or replace function public._take_spare_seat_if_any(
    p_organisation_id uuid,
    p_product         public.licence_product
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_spare uuid;
begin
    select l.id into v_spare
      from public.licence l
     where l.organisation_id = p_organisation_id
       and l.product         = p_product
       and public._seat_is_spare(l.assignee_id, l.held_for_invitation_id)
     -- A seat that has already granted its 200 GB this calendar month is worth
     -- nothing to the next holder, so it goes LAST. See the header: without this the
     -- seat handed back is the seat handed straight out again, and a school with
     -- three seats realises one seat's funding. `false` sorts first, so an unspent
     -- seat wins; created_at and id break the tie exactly as they always did.
     order by exists (select 1
                        from public.flow_usage_period f
                       where f.funding_licence_id = l.id
                         and f.period_start       = date_trunc('month', now())::date),
              l.created_at,
              l.id
     limit 1
       for update skip locked;

    return v_spare;
end;
$$;

comment on function public._take_spare_seat_if_any(uuid, public.licence_product) is
    'A28 — THE organisation spare-seat pick, shared by every caller that hands out a seat: the members table''s licence control and the invited row''s (both through _take_spare_seat, which adds the raise), and invite_organisation_members_by_email, which reserves at mint and treats "no spare" as an ordinary answer rather than an error. Picks a seat of that product that is spare by _seat_is_spare (0117) - assigned to nobody AND not held for a live invitation - PREFERRING ONE THAT HAS NOT ALREADY FUNDED THIS CALENDAR MONTH, then oldest, then id, with `for update skip locked`, so two admins handing out the last two seats each get one rather than serialising onto the same row. Returns NULL when nothing is spare; _take_spare_seat is the wrapper that turns that into the one no-spare sentence. Calling it repeatedly in ONE transaction is safe only because the caller writes its reservation between calls: skip locked does not skip a row this transaction locked, and it is _seat_is_spare reading the caller''s own uncommitted write that moves the pick on. The funding preference is money, not taste (ADR-0055 §2.3, corrected 2026-08-12): a photographer licence funds 200 GB per month IN TOTAL, so a spent seat is worth nothing to its next holder. It is a PREFERENCE and never a filter. It PICKS ONLY and writes nothing: the caller decides whether the seat becomes assigned or reserved, and must null any dead held_for_invitation_id in that same statement, because licence_assignee_or_reservation forbids both columns being set at once. Must be called with the organisation row already locked. Internal: granted to nobody.';

revoke all on function public._take_spare_seat_if_any(uuid, public.licence_product) from public, anon, authenticated;
