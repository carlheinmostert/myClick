-- public._take_spare_seat
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _take_spare_seat(organisation, product) -> licence id
--
-- ONE COPY OF THE SPARE-SEAT PICK, and one copy of the sentence an administrator
-- reads when there is not one. Two callers need it now: the members table's control
-- (set_organisation_member_licence) and the invited row's
-- (set_organisation_invitation_licence). Two hand-written copies of a `for update
-- skip locked` pick is how the pool comes to be counted one way for a member and
-- another way for an invitation, which is precisely the over-allocation 0117 exists
-- to prevent.
--
-- IT ONLY PICKS. It does not assign, does not reserve and writes nothing at all --
-- the caller decides whether the seat ends up with an account (assign_licence /
-- sponsor_stream_seat) or held for an invitation. Keeping the pick separate from the
-- write is what lets both callers share it without either inheriting the other's
-- guards.
--
-- IT MUST BE CALLED WITH THE ORGANISATION ROW ALREADY LOCKED, and both callers do
-- that as their first act. This function deliberately does NOT take that lock
-- itself: taking it here would be the second place the slice's lock order is
-- decided, and a helper that quietly acquires a lock its caller thinks it already
-- holds is how an ordering inverts. Lock order for this slice is ORGANISATION, then
-- LICENCE; this is the LICENCE step.
--
-- `for update skip locked` IS DELIBERATE, and inherited verbatim from the pick this
-- replaces. Two admins handing out the last TWO seats concurrently must each get
-- one, not serialise onto the same row and have one of them fail. skip locked is
-- what makes the INVENTORY the constraint rather than the lock queue.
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
-- NO SPARE IS A PLAIN raise, NOT sqlstate 40001, and the reasoning is
-- set_organisation_member_licence's, moved here with the code it belongs to:
-- republish_stream_blob uses 40001 because its caller is meant to re-read and retry
-- automatically. The opposite is wanted here. When two admins hand out the last two
-- seats and one loses, the loser must NOT retry -- a machine that auto-retries this
-- is a machine handing out a seat the Organisation does not have.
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
-- set_organisation_member_licence and set_organisation_invitation_licence are the only
-- controls the web console has and NEITHER names a seat -- web/console/actions.js
-- sends the person and the product, and the server resolves the seat. assign_licence
-- can name one and is called from iOS. So the console cannot work around the pick, and
-- a preference written into either caller would have to be written into both.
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
create or replace function public._take_spare_seat(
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

    if v_spare is null then
        raise exception 'This Organisation has no spare % seat to give out. Request more seats from the dashboard, or take one back from somebody who is not using it.',
            p_product;
    end if;

    return v_spare;
end;
$$;

comment on function public._take_spare_seat(uuid, public.licence_product) is
    'ONE copy of the organisation spare-seat pick, shared by the members table''s licence control and the invited row''s. Picks a seat of that product that is spare by _seat_is_spare (0117) - assigned to nobody AND not held for a live invitation - PREFERRING ONE THAT HAS NOT ALREADY FUNDED THIS CALENDAR MONTH, then oldest, then id, with `for update skip locked`, so two admins handing out the last two seats each get one rather than serialising onto the same row. The funding preference is money, not taste (ADR-0055 §2.3, corrected 2026-08-12): a photographer licence funds 200 GB per month IN TOTAL, so a spent seat is worth nothing to its next holder. Seats of one subscription share a created_at to the microsecond, so without the preference the order collapsed to the id and the seat just handed back was deterministically handed straight out again - measured, a school with three seats and three photographers rotated through the console realised 200 GB of funding instead of 600 and drew its whole pack, while the same three seats held concurrently realised 600. It is a PREFERENCE and never a filter: when every spare seat is spent one is still handed out, because refusing to seat a colleague over an allowance is worse than seating them at zero. A no-op for streaming seats, which never appear in flow_usage_period.funding_licence_id. It PICKS ONLY and writes nothing: the caller decides whether the seat becomes assigned or reserved, and the caller must null any dead held_for_invitation_id in that same statement, because licence_assignee_or_reservation forbids both columns being set at once. Must be called with the organisation row already locked - it deliberately does not take that lock, so the slice''s lock order is decided in one place. No spare raises a plain error, never a serialisation failure: the loser of a race must not retry. Internal: granted to nobody.';

revoke all on function public._take_spare_seat(uuid, public.licence_product) from public, anon, authenticated;
