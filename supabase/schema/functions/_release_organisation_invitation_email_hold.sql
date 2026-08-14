-- public._release_organisation_invitation_email_hold
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _release_organisation_invitation_email_hold(invitation) -> void
--
-- A28. THE ONE PLACE A HELD-BACK INVITATION EMAIL IS LET GO.
--
-- invite_organisation_members_by_email mints an invitation it could not seat with
-- email_state = 'awaiting_seat', the promised product on the row and the reason
-- beside it. The founder's rule for those rows is that "they go the moment a seat is
-- reserved for them". This is that moment, written once so the two ways it can arrive
-- — a seat reserved, or the promise withdrawn to None — cannot disagree about what
-- "let go" means.
--
-- IT CLEARS THE PROMISE IN THE SAME STATEMENT THAT QUEUES THE MAIL, because 0127's
-- pairing constraint says a row may carry awaiting_licence_product only while it is
-- in 'awaiting_seat'. Two statements would be two chances to leave a row promising a
-- licence with its email already queued — which is the whole A28 defect coming back,
-- one column at a time.
--
-- email_occurred_at IS DELIBERATELY NOT BUMPED. It is half of Resend's
-- Idempotency-Key and was stamped at mint. Nothing was ever sent for this invitation,
-- so there is nothing to be deduplicated against, and leaving it alone keeps the key
-- meaning "this invitation, this owed email" rather than "the last time somebody
-- pressed something". resend_organisation_invitation_email bumps it precisely because
-- there it IS a second send of a mail that already went.
--
-- THE ATTEMPT COUNTER AND THE ERROR ARE RESET, because both describe a delivery that
-- never started. Leaving email_last_error standing would put "this Organisation has
-- no spare photographer seat right now" on a row whose seat has just been reserved.
--
-- IT KICKS THE DRAIN, for the reason the mint does: cron is a backstop, and a missing
-- Vault secret must fail the press LOUD rather than leave the console painting an
-- invitation as sent while nothing left. The dispatcher raises when it cannot
-- authenticate, and that raise takes the whole reservation with it — which is correct.
-- Nothing here retries and nothing waits: the console re-reads the Members table, and
-- the row moves from "Waiting for a ... seat" to "Awaiting email verification" on its
-- own.
--
-- IT IS A NO-OP ON A ROW THAT IS NOT HELD. The `where` clause is the guard, so a
-- caller that asks twice, or asks about an invitation whose email is already pending,
-- changes nothing and kicks nothing.
-- ---------------------------------------------------------------------------
create or replace function public._release_organisation_invitation_email_hold(
    p_invitation_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_released uuid;
begin
    update public.organisation_invitation i
       set email_state              = 'pending',
           awaiting_licence_product = null,
           email_available_at       = now(),
           email_occurred_at        = coalesce(i.email_occurred_at, now()),
           email_locked_at          = null,
           email_attempt_count      = 0,
           email_last_error         = null,
           email_sent_at            = null
     where i.id = p_invitation_id
       and i.email_state = 'awaiting_seat'
    returning i.id into v_released;

    if v_released is null then
        return;
    end if;

    perform private.dispatch_organisation_invitation_emails_from_cron();
end;
$$;

comment on function public._release_organisation_invitation_email_hold(uuid) is
    'A28 — lets go of an invitation email held back for want of a seat: moves email_state from ''awaiting_seat'' to ''pending'', clears the promised product in the SAME statement (0127''s pairing constraint forbids carrying one outside the hold), resets the attempt counter and the stored reason, and kicks the Resend drain. Called from set_organisation_invitation_licence on both of its releasing presses - a product, which keeps the promise, and None, which withdraws it and sends the invitation naming no licence rather than leaving a row waiting forever. email_occurred_at is deliberately NOT bumped: nothing was ever sent, so there is nothing for Resend to deduplicate against. A no-op on any row that is not held. Internal: granted to nobody.';

revoke all on function public._release_organisation_invitation_email_hold(uuid) from public, anon, authenticated;
