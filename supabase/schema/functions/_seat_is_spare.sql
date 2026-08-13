-- public._seat_is_spare
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _seat_is_spare(assignee_id, held_for_invitation_id) -> boolean
--
-- THE ONE ANSWER TO "IS THIS SEAT STILL IN THE POOL". Until 0117 the answer was
-- `assignee_id is null`, written out in eight places. A seat can now also be HELD
-- for somebody who has not arrived, and a held seat is OUT of the pool -- it must
-- be, or an admin can over-allocate and the "no seats left" rule this console is
-- built on becomes a lie.
--
-- IT TAKES COLUMNS, NOT A LICENCE ID, on purpose. Every caller is already scanning
-- public.licence and has both values in hand, so passing them avoids a correlated
-- re-read of the row the caller is standing on -- and, more importantly, it makes
-- this usable inside the WHERE of a `for update skip locked` pick, where a lookup by
-- id would be a second visit to the same row under a different snapshot.
--
-- A LAPSED RESERVATION IS SPARE AGAIN, WITH NOTHING RUNNING. That is the whole
-- design of 0117: nothing in this schema fires at an invitation's expiry, so a
-- reservation released by stamping the licence row would strand every expired one
-- until somebody built the sweep that does not exist. Here the seat simply stops
-- being held the instant _organisation_invitation_is_live goes false.
--
-- AND THE STALE POINTER IS THE TRAP THIS FILE CANNOT FIX ALONE. A lapsed
-- reservation leaves held_for_invitation_id SET while this function says "spare".
-- 0117's licence_assignee_or_reservation forbids assignee_id and
-- held_for_invitation_id being set together, so re-using that seat WITHOUT clearing
-- the dead pointer throws a constraint violation instead of working -- and it
-- surfaces as a raw 23514 naming a constraint, which is nothing an administrator can
-- act on.
--
-- So every writer that sets a NON-NULL assignee_id nulls held_for_invitation_id in
-- the SAME statement. There are FIVE of them: assign_licence, sponsor_stream_seat,
-- transfer_licence, propose_capture, and the redemption bind in
-- accept_organisation_invitation. The three writers that only ever set assignee_id
-- to NULL -- revoke_licence, withdraw_stream_sponsorship and
-- remove_organisation_member -- need nothing, because the constraint cannot be
-- violated by clearing a column.
--
-- _take_spare_seat is deliberately NOT on that list: it writes nothing at all, it
-- only picks. set_organisation_invitation_licence is not on it either -- it
-- OVERWRITES the pointer with the new invitation rather than nulling it, which
-- satisfies the constraint the same way because assignee_id stays null.
--
-- If a NINTH writer of assignee_id is ever added, this is the line it needs.
--
-- STABLE, not IMMUTABLE, because the helper it calls reads a table and calls now().
-- ---------------------------------------------------------------------------
create or replace function public._seat_is_spare(
    p_assignee_id             uuid,
    p_held_for_invitation_id  uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select p_assignee_id is null
       and (p_held_for_invitation_id is null
            or not public._organisation_invitation_is_live(p_held_for_invitation_id));
$$;

comment on function public._seat_is_spare(uuid, uuid) is
    'The ONE answer to whether an organisation seat is still in the pool (0117). Spare means assigned to nobody AND not held for a live invitation; a held seat is out of the pool immediately, which is what stops an admin over-allocating. Takes the two columns rather than a licence id so it can sit inside a `for update skip locked` spare pick without re-reading the row. A reservation whose invitation has been cancelled, has expired or has been redeemed makes the seat spare again with nothing running - but leaves held_for_invitation_id set, so every writer that sets a non-null assignee_id must null it in the same statement or licence_assignee_or_reservation refuses the write. Internal: granted to nobody.';

revoke all on function public._seat_is_spare(uuid, uuid) from public, anon, authenticated;
