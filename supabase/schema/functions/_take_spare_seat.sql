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
     order by l.created_at, l.id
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
    'ONE copy of the organisation spare-seat pick, shared by the members table''s licence control and the invited row''s. Picks the oldest seat of that product that is spare by _seat_is_spare (0117) - assigned to nobody AND not held for a live invitation - with `for update skip locked`, so two admins handing out the last two seats each get one rather than serialising onto the same row. It PICKS ONLY and writes nothing: the caller decides whether the seat becomes assigned or reserved, and the caller must null any dead held_for_invitation_id in that same statement, because licence_assignee_or_reservation forbids both columns being set at once. Must be called with the organisation row already locked - it deliberately does not take that lock, so the slice''s lock order is decided in one place. No spare raises a plain error, never a serialisation failure: the loser of a race must not retry. Internal: granted to nobody.';

revoke all on function public._take_spare_seat(uuid, public.licence_product) from public, anon, authenticated;
