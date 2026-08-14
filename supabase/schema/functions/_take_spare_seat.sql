-- public._take_spare_seat
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _take_spare_seat(organisation, product) -> licence id
--
-- ONE COPY OF THE SENTENCE AN ADMINISTRATOR READS WHEN THERE IS NOT A SPARE SEAT.
-- Two callers need it: the members table's control (set_organisation_member_licence)
-- and the invited row's (set_organisation_invitation_licence). For both of them, an
-- Organisation with nothing spare is an ERROR — the administrator pressed a control
-- that cannot do what it says, and the press must not half-succeed.
--
-- THE PICK ITSELF MOVED TO _take_spare_seat_if_any (A28), AND ITS HEADER WENT WITH
-- IT. Read that file for which seat is chosen and why — the funding preference, the
-- `for update skip locked`, the 0117 definition of spare, and the reason the caller
-- must clear a dead reservation pointer in its own statement. This function is now
-- the pick plus the raise, and nothing else, so there is still exactly ONE definition
-- of "spare" in the schema.
--
-- WHY THE SPLIT. invite_organisation_members_by_email reserves a seat per address
-- inside the mint (A28), and a batch of forty addresses against twelve spare seats
-- must mint all forty: the twenty-eight with no seat are HELD UNSENT, not refused,
-- and the batch never rolls back. "No spare" is an ordinary answer there and an error
-- here, and one function cannot honestly be both. Catching this raise instead would
-- have meant an exception block — a subtransaction per address, catching by message
-- text — which is the exception-driven control flow this project bans, for the reason
-- it bans it: the day somebody rewords the sentence below, the mint starts swallowing
-- genuine faults.
--
-- NO SPARE IS A PLAIN raise, NOT sqlstate 40001, and the reasoning is
-- set_organisation_member_licence's, moved here with the code it belongs to:
-- republish_stream_blob uses 40001 because its caller is meant to re-read and retry
-- automatically. The opposite is wanted here. When two admins hand out the last two
-- seats and one loses, the loser must NOT retry -- a machine that auto-retries this
-- is a machine handing out a seat the Organisation does not have.
--
-- IT MUST BE CALLED WITH THE ORGANISATION ROW ALREADY LOCKED, and both callers do
-- that as their first act. Lock order for this slice is ORGANISATION, then LICENCE;
-- the pick below is the LICENCE step.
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
    v_spare := public._take_spare_seat_if_any(p_organisation_id, p_product);

    if v_spare is null then
        raise exception 'This Organisation has no spare % seat to give out. Request more seats from the dashboard, or take one back from somebody who is not using it.',
            p_product;
    end if;

    return v_spare;
end;
$$;

comment on function public._take_spare_seat(uuid, public.licence_product) is
    'The organisation spare-seat pick PLUS the one no-spare sentence, shared by the members table''s licence control and the invited row''s. A28 moved the pick itself to _take_spare_seat_if_any so invite_organisation_members_by_email can reserve at mint and treat "no spare" as an ordinary answer (the batch holds those invitations unsent rather than failing), while these two controls still get an error - catching this raise instead would have meant a subtransaction per address and a catch on message text, which is the exception-driven control flow this project bans. There is still exactly ONE definition of spare. No spare raises a plain error, never a serialisation failure: the loser of a race must not retry. Must be called with the organisation row already locked. Internal: granted to nobody.';

revoke all on function public._take_spare_seat(uuid, public.licence_product) from public, anon, authenticated;
