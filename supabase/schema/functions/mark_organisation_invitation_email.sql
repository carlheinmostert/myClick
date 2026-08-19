-- public.mark_organisation_invitation_email
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- mark_organisation_invitation_email(invitation, state, error, provider_message_id)
--   -> the email_state the row ended up in, or NULL if it was not claimed
--
-- A20. Same three accepted states and bounded retry as
-- mark_account_notice_delivery. The invitation email is not re-armed mid-send
-- the way a sponsorship notice is (there is no ON CONFLICT re-arm on this
-- table), so there is no newer-event guard — a mid-flight cancel still ends as
-- sent if Resend accepted it, which is honest: the email went.
--
-- ---------------------------------------------------------------------------
-- A48 — THE FOURTH ARGUMENT, AND WHY IT LANDS HERE RATHER THAN IN A CALL OF ITS OWN
-- ---------------------------------------------------------------------------
-- The probe that opened A48 found that Resend's send response carries exactly one field,
-- `{ "id": "<uuid>" }`, and that the bounce webhook carries the same uuid as
-- data.email_id. That id is therefore the ONLY join a later bounce has back to this row,
-- and _shared/email.ts was discarding the entire response body — so there was no key at
-- all, and a bounce could not be attached to an invitation by any means.
--
-- It is recorded HERE, on the mark, because the mark is already the one write that
-- follows a send and it is already atomic with the state transition. A dedicated
-- "record the id" RPC would be a second round trip on the hot path of a batch drain and
-- a second thing that can fail INDEPENDENTLY of the state — leaving rows marked 'sent'
-- with no id, which is exactly the untrackable state this argument exists to remove.
--
-- IT IS ONLY WRITTEN ON A SUCCESSFUL SEND, and the coalesce is what says so. A retry
-- marks 'pending' with a NULL id, and overwriting a real id with that null would throw
-- away the join for the attempt that DID go out. A re-send that succeeds overwrites it
-- deliberately: a bounce belongs to the attempt it names, and the newest attempt is the
-- one an administrator is waiting on.
--
-- A NULL id ON A 'sent' ROW IS A REAL STATE and not a defect to raise on. If Resend ever
-- answers 2xx with a body this codebase cannot read an id out of, the email HAS BEEN
-- SENT; refusing the mark would roll the row back to 'pending' and mail a real parent
-- twice. An untrackable send is a smaller failure than a duplicated one, so the row is
-- marked sent and simply cannot be joined to a later bounce. THE DISPATCHER LOGS IT
-- rather than passing it over in silence.
--
-- The DROP that this signature change required, and the ACL scar behind it, are in
-- migration 0136.
-- ---------------------------------------------------------------------------
create or replace function public.mark_organisation_invitation_email(
    p_invitation_id       uuid,
    p_state               text,
    p_error               text default null,
    p_provider_message_id text default null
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
           -- A48. See the header: a null from a retry must not erase the id of an
           -- attempt that actually reached Resend.
           email_provider_message_id = coalesce(
               nullif(p_provider_message_id, ''), email_provider_message_id),
           -- A48. A SUCCESSFUL SEND CLEARS THE PREVIOUS ATTEMPT'S BOUNCE. Without this a
           -- re-send to a corrected address would keep rendering "not delivered" from the
           -- bounce of the address that was wrong, and the administrator who just fixed
           -- it would have no way to tell the console they had. The bounce that matters
           -- is the one belonging to the current provider id, and these three columns
           -- move as one with it. The audit row already written for the old bounce stays,
           -- because that bounce did happen.
           email_bounced_at = case when p_state = 'sent' then null else email_bounced_at end,
           email_bounce_kind = case when p_state = 'sent' then null else email_bounce_kind end,
           email_bounce_detail = case when p_state = 'sent' then null else email_bounce_detail end,
           email_delivered_at = case when p_state = 'sent' then null else email_delivered_at end,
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

comment on function public.mark_organisation_invitation_email(uuid, text, text, text) is
    'A20 / A48 — service-role mark for the organisation-invitation email drain. Marks a claimed invitation email sent, failed, or pending for bounded retry (five attempts, backoff). A48 added p_provider_message_id: Resend''s send response carries only an id, that id is the only join a later bounce webhook has back to this row, and the transport was discarding the whole response body — so there was no key at all. It is recorded on the mark because the mark is already the atomic write that follows a send; a null from a retry never erases a real id, and a successful send clears the previous attempt''s bounce and delivery stamps so a re-send to a corrected address stops reading "not delivered".';

revoke execute on function public.mark_organisation_invitation_email(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.mark_organisation_invitation_email(uuid, text, text, text) to service_role;
