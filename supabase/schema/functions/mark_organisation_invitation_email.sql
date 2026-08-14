-- public.mark_organisation_invitation_email
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- mark_organisation_invitation_email(invitation, state, error)
--   -> the email_state the row ended up in, or NULL if it was not claimed
--
-- A20. Same three accepted states and bounded retry as
-- mark_account_notice_delivery. The invitation email is not re-armed mid-send
-- the way a sponsorship notice is (there is no ON CONFLICT re-arm on this
-- table), so there is no newer-event guard — a mid-flight cancel still ends as
-- sent if Resend accepted it, which is honest: the email went.
-- ---------------------------------------------------------------------------
create or replace function public.mark_organisation_invitation_email(
    p_invitation_id uuid,
    p_state         text,
    p_error         text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_state text;
begin
    if p_state not in ('sent', 'failed', 'pending') then
        raise exception 'mark_organisation_invitation_email: unsupported state %', p_state;
    end if;

    update public.organisation_invitation
       set email_state = case
               when p_state = 'pending' and email_attempt_count >= 5 then 'failed'
               else p_state
           end,
           email_sent_at = case when p_state = 'sent' then now() else email_sent_at end,
           email_locked_at = null,
           email_last_error = case when p_state = 'sent' then null else nullif(p_error, '') end,
           email_available_at = case
               when p_state = 'pending' and email_attempt_count < 5 then
                   now() + (least(60, 5 * greatest(email_attempt_count, 1)) * interval '1 minute')
               else email_available_at
           end
     where id = p_invitation_id
       and email_state = 'sending'
     returning email_state into v_state;

    return v_state;
end;
$$;

comment on function public.mark_organisation_invitation_email(uuid, text, text) is
    'A20 — service-role mark for the organisation-invitation email drain. Marks a claimed invitation email sent, failed, or pending for bounded retry (five attempts, backoff).';

revoke execute on function public.mark_organisation_invitation_email(uuid, text, text) from public, anon, authenticated;
grant execute on function public.mark_organisation_invitation_email(uuid, text, text) to service_role;
