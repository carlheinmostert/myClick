-- public.request_organisation_seat_change
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- request_organisation_seat_change(organisation, photographer, streaming, topup, note)
--   -> the request id
--
-- IT RECORDS A REQUEST. IT CHARGES NOBODY, AND IT IS NO LONGER THE LICENCES PAGE'S
-- BUTTON.
--
-- WHAT CHANGED, AND WHY THIS HEADER IS NOT THE ONE IT WAS. Until 2026-08-15 this
-- paragraph read, in as many words: "The console button therefore reads 'Request
-- these changes' and must never read Buy, Pay, Purchase or Checkout. A button that
-- says Buy over a function that records an intention is a lie told to somebody
-- spending money, which is the worst place in the product to tell one."
--
-- That reasoning was correct and it is kept, unchanged, about THIS function. What
-- changed is which function the button presses.
-- docs/organisation-licences-page-design.md rejects the request framing outright (§1):
-- an administrator assembled a basket, pressed a button, and was told that nothing had
-- been charged and nothing had changed and that we would come back to them -- an
-- accurate description of what this does, and a gesture nobody buying anything
-- anywhere else recognises. The page is now an ORDER, and the button calls
-- place_organisation_seat_order, which PROVISIONS the seats and records a priced,
-- immutable row to be invoiced on terms.
--
-- The instruction above is what made that a single piece of work rather than two. The
-- new copy ("Update licences. Seats go live at once.") could not ship over this
-- function without becoming exactly the lie the old paragraph named, so the
-- provisioning and the words landed in the same commit -- and this header stopped
-- mandating copy for a surface it no longer owns on the same day.
--
-- IT IS KEPT, NOT DELETED. Requests already recorded are real history; the withdraw
-- path still reads them, get_organisation_dashboard still surfaces the newest open
-- one, and 0115's contract test still exercises every rule below. What no longer
-- calls it is web/console -- see the note in web/console/api.js. A school with an
-- open request that then places an order has that request marked superseded in the
-- same transaction, so the console never shows "we have not come back to you yet"
-- about seats the school is already holding.
--
-- THE MONEY RULE STILL HOLDS FOR THIS TABLE. organisation_seat_change_request carries
-- no price, no currency and no invoice reference, and 0115's test FAILS THE BUILD if
-- one ever appears. That guard is not obsolete now that money exists: it is what kept
-- a request from quietly becoming a purchase without anybody deciding to. The order
-- is a NEW table beside it, with its own money and its own guarantees.
--
-- ABSOLUTE TARGETS, NOT DELTAS, for both seat products. A delta recorded against a
-- moving inventory goes stale the moment anything else changes, and an operator
-- reading the row a week later could not tell what it meant. p_flow_pack_topup_gb is
-- the deliberate exception and is an AMOUNT: a prepaid pack rolls over and cannot be
-- reduced, so there is nothing a lower target could mean.
--
-- THE FLOOR IS SEATS OUT OF THE POOL, NOT SEATS OWNED, and it is checked per product
-- because photographer and streaming run out separately. Out of the pool means
-- assigned OR held for somebody who has been invited (0117) -- this paragraph said
-- "seats handed out" for twelve migrations after the code had stopped meaning that,
-- and the design document caught it (§11.1) while the error text below had been
-- correct all along. Asking for fewer seats than there are people holding one is a
-- request nobody could fulfil without taking a seat off somebody, and choosing WHO is
-- not something a stepper may decide. The refusal names the number in words, so the
-- administrator knows how many people to take a seat back from first.
--
-- THE ORGANISATION ROW IS LOCKED FIRST, so the floor cannot move under the check —
-- otherwise an admin assigning the last seat concurrently would leave a recorded
-- request for fewer seats than are held.
--
-- ANY PRIOR OPEN REQUEST IS SUPERSEDED, in the same transaction. "The newest open
-- request" is then unambiguous and neither the dashboard nor an operator ever has to
-- choose between two. A superseded row is marked 'withdrawn' with a note saying so,
-- rather than deleted: what was asked for and then changed is a real record.
-- ---------------------------------------------------------------------------
create or replace function public.request_organisation_seat_change(
    p_organisation_id     uuid,
    p_photographer_seats  integer,
    p_streaming_seats     integer,
    p_flow_pack_topup_gb  numeric default 0,
    p_note                text    default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_assigned_photographer integer;
    v_assigned_streaming    integer;
    v_topup                 numeric := coalesce(p_flow_pack_topup_gb, 0);
    v_id                    uuid;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'request_organisation_seat_change: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;
    if p_photographer_seats is null or p_streaming_seats is null then
        raise exception 'request_organisation_seat_change: both seat counts must be given as totals, not left null';
    end if;
    if p_photographer_seats < 0 or p_streaming_seats < 0 then
        raise exception 'request_organisation_seat_change: a seat count cannot be negative';
    end if;
    if v_topup < 0 then
        raise exception 'request_organisation_seat_change: a Flow pack top-up cannot be negative. A pack rolls over and cannot be reduced.';
    end if;

    -- Lock first, so the floor below is measured against an inventory nobody else
    -- can move while this is decided.
    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    -- THE FLOOR IS SEATS OUT OF THE POOL, NOT SEATS ASSIGNED (0117). A seat HELD for
    -- somebody who has been invited is out of the pool exactly as an assigned one
    -- is, so it has to raise the floor too. Counting only assignees would let an
    -- admin request fewer seats than there are reservations, and the request would
    -- then be unfulfillable without quietly cancelling somebody's invitation --
    -- which is the same over-allocation this floor exists to prevent, arriving by
    -- the other door. _seat_is_spare is the ONE definition of "still in the pool",
    -- so this count and the spare pick can never drift apart.
    select count(*) filter (where l.product = 'photographer'),
           count(*) filter (where l.product = 'streaming')
      into v_assigned_photographer, v_assigned_streaming
      from public.licence l
     where l.organisation_id = p_organisation_id
       and not public._seat_is_spare(l.assignee_id, l.held_for_invitation_id);

    if p_photographer_seats < v_assigned_photographer then
        raise exception 'request_organisation_seat_change: % photographer seats are handed out or held for somebody who has been invited, so the request cannot be for fewer than %. Take a seat back from somebody first, or cancel a reservation.',
            v_assigned_photographer, v_assigned_photographer;
    end if;
    if p_streaming_seats < v_assigned_streaming then
        raise exception 'request_organisation_seat_change: % streaming seats are handed out or held for somebody who has been invited, so the request cannot be for fewer than %. Take a seat back from somebody first, or cancel a reservation.',
            v_assigned_streaming, v_assigned_streaming;
    end if;

    update public.organisation_seat_change_request
       set state        = 'withdrawn',
           settled_at   = now(),
           settled_note = 'superseded'
     where organisation_id = p_organisation_id
       and state = 'open';

    insert into public.organisation_seat_change_request
        (organisation_id, requested_by, target_photographer_seats,
         target_streaming_seats, flow_pack_topup_gb, note)
    values
        (p_organisation_id, auth.uid(), p_photographer_seats,
         p_streaming_seats, v_topup, p_note)
    returning id into v_id;

    -- A41: ONE row, where this used to write the identical detail to two logs.
    -- A24 still holds on the invoice: a basket request is an Order and carries no invoice
    -- number until billing exists, so the column is left null here and a later row --
    -- settle_organisation_seat_order's -- is where one arrives. The log is append-only, so
    -- it is never back-filled onto this one.
    perform public._audit_append(
        null, 'organisation.seat_change_requested', 'organisation', p_organisation_id,
        jsonb_build_object('photographer_seats', p_photographer_seats,
                           'streaming_seats', p_streaming_seats,
                           'flow_pack_topup_gb', v_topup,
                           'request_id', v_id),
        p_audience => 'organisation', p_organisation_id => p_organisation_id
    );

    return v_id;
end;
$$;

comment on function public.request_organisation_seat_change(uuid, integer, integer, numeric, text) is
    'Records an Organisation admin''s request to change their seat counts or top up their prepaid Flow pack. IT RECORDS A REQUEST AND CHARGES NOBODY: nothing here mints or retires a seat. IT IS NO LONGER THE LICENCES PAGE''S BUTTON -- that page places an ORDER through place_organisation_seat_order, which provisions immediately and is invoiced on terms; this is kept because requests already recorded are real history, the withdraw path reads them, and the dashboard still surfaces the newest open one. A school that places an order has any open request marked superseded in the same transaction. Seat figures are ABSOLUTE TARGETS, floored per product at the seats OUT OF THE POOL -- assigned or held for somebody who has been invited (0117), which this comment described as merely "handed out" for twelve migrations after the code had stopped meaning that -- because choosing whose seat to take away is not a stepper''s decision; the pack figure is a top-up AMOUNT, because a pack cannot go down. Locks the organisation row so the floor cannot move under the check, and supersedes any prior open request so "the newest open request" is unambiguous.';

revoke execute on function public.request_organisation_seat_change(uuid, integer, integer, numeric, text) from public, anon;
grant  execute on function public.request_organisation_seat_change(uuid, integer, integer, numeric, text)  to authenticated;
