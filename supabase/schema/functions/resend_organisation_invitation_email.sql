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
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'resend_organisation_invitation_email: caller is not an admin of %',
            p_organisation_id
            using errcode = '42501';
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
    'A20 — admin re-queue of the invitation email on an existing live addressed invitation, then kick the Resend drain. Never mints a second invitation. Bumps email_occurred_at for a fresh Resend Idempotency-Key.';

revoke execute on function public.resend_organisation_invitation_email(uuid, uuid) from public, anon;
grant  execute on function public.resend_organisation_invitation_email(uuid, uuid) to authenticated;
