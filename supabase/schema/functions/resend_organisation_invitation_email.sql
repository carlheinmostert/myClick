-- public.resend_organisation_invitation_email
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- resend_organisation_invitation_email(organisation, invitation)
--   -> void
--
-- A20 follow-on (2026-08-14). Re-queues the invitation email on an EXISTING live
-- addressed invitation and kicks the Resend drain. Does NOT mint a second
-- invitation. Bumps email_occurred_at so Resend's Idempotency-Key is new (same
-- invitation id with the old occurred_at would be swallowed as a duplicate send).
--
-- Admin-gated. Refuses cancelled, expired, redeemed, or unaddressed rows — those
-- have no email to resend. Fails loud if the drain cannot be invoked (missing
-- Vault secret / edge URL), so the console never paints success for a no-op.
--
-- A28 — IT ALSO REFUSES A ROW WHOSE FIRST EMAIL NEVER WENT. An invitation minted
-- promising a licence that could not be seated sits at email_state = 'awaiting_seat'
-- and has been emailed NOTHING. Re-sending it would queue a mail that names no
-- licence for somebody who was promised one, which is the one thing A28 exists to
-- prevent. The refusal is checked BEFORE the update and raises in its own words,
-- rather than being folded into the predicate below: a held row falling through to
-- "no live addressed invitation" would tell an administrator their invitation is dead
-- when it is fine and simply waiting for a seat. The console does not offer Re-send
-- on those rows either, so this is the second lock on a door that should already be
-- shut.
-- ---------------------------------------------------------------------------
create or replace function public.resend_organisation_invitation_email(
    p_organisation_id uuid,
    p_invitation_id   uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_request_id bigint;
    v_awaiting   public.licence_product;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'resend_organisation_invitation_email: caller is not an admin of %',
            p_organisation_id
            using errcode = '42501';
    end if;

    -- A28. Nothing was ever sent to this address, so there is nothing to re-send.
    select i.awaiting_licence_product into v_awaiting
      from public.organisation_invitation i
     where i.id = p_invitation_id
       and i.organisation_id = p_organisation_id
       and i.email_state = 'awaiting_seat';

    if v_awaiting is not null then
        raise exception 'resend_organisation_invitation_email: nothing has been emailed to this address yet - it is waiting for a % seat. Give them one from their Members row and the invitation goes straight out.',
            v_awaiting
            using errcode = 'insufficient_privilege';
    end if;

    update public.organisation_invitation i
       set email_state         = 'pending',
           email_available_at  = now(),
           email_occurred_at   = now(),
           email_locked_at     = null,
           email_attempt_count = 0,
           email_last_error    = null,
           email_sent_at       = null
     where i.id = p_invitation_id
       and i.organisation_id = p_organisation_id
       and i.addressee_email is not null
       and i.revoked_at is null
       and i.expiry >= now()
       and i.used_count < i.max_uses;

    if not found then
        raise exception
            'resend_organisation_invitation_email: no live addressed invitation % on organisation %',
            p_invitation_id, p_organisation_id
            using errcode = 'P0002';
    end if;

    -- Kick the drain now. Cron remains the backstop; this is so Re-send and mint
    -- do not wait a minute, and so a missing Vault secret fails this call loud.
    v_request_id := private.dispatch_organisation_invitation_emails_from_cron();
    if v_request_id is null then
        raise exception
            'resend_organisation_invitation_email: drain did not accept the send request';
    end if;
end;
$$;

comment on function public.resend_organisation_invitation_email(uuid, uuid) is
    'A20 / A28 — admin re-queue of the invitation email on an existing live addressed invitation, then kick the Resend drain. Never mints a second invitation. Bumps email_occurred_at for a fresh Resend Idempotency-Key. A28: refuses a row still waiting for a seat (email_state = ''awaiting_seat''), because nothing was ever sent to it and re-sending would queue a mail naming no licence for somebody who was promised one - the refusal names the product they are waiting for and points at the Members row.';

revoke execute on function public.resend_organisation_invitation_email(uuid, uuid) from public, anon;
grant  execute on function public.resend_organisation_invitation_email(uuid, uuid) to authenticated;
