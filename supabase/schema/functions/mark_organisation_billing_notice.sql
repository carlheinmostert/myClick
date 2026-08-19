-- public.mark_organisation_billing_notice
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- mark_organisation_billing_notice(notice, state, error) -> the state it settled on
--
-- A58. The other half of claim_organisation_billing_notices. Body and retry policy copied
-- from mark_organisation_invitation_email: five attempts, backoff of five minutes per
-- attempt capped at an hour, and the update is gated on `email_state = 'sending'` so a
-- mark can only land on a row this drain actually holds.
--
-- ---------------------------------------------------------------------------
-- THIS FUNCTION CANNOT MARK A WARNING DELIVERED, AND THAT IS THE POINT
-- ---------------------------------------------------------------------------
-- Its state vocabulary is sent / failed / pending, exactly as the invitation mark's is,
-- and there is deliberately no fourth value and no write to delivered_at anywhere in it.
--
-- 'sent' MEANS THE SEND CALL RETURNED. That is a fact about our own outbound leg. Whether
-- a mailbox accepted the mail is a fact only the provider has, it arrives later and out of
-- band, and lane bounce-ingestion is what ingests it into delivered_at / bounced_at.
--
-- If this function could stamp delivery, the fail-closed gate in
-- _sweep_organisation_billing_deadlines would be reading a claim the mailer made about
-- itself - and a system that certifies its own delivery has not proved delivery, it has
-- restated its intention. The gate is only worth having because the evidence comes from
-- somewhere this lane cannot reach.
--
-- A FAILED WARNING IS NOT A HOLD, AND DOES NOT NEED TO BE. Nothing here touches
-- organisation.billing_start_hold_reason: the sweep works the hold out from the notice row
-- when the deadline arrives, so a warning that exhausts its retries today is simply a
-- warning with email_state = 'failed' and no delivered_at, which is one of the four
-- refusals phase 3 already makes. One place decides whether billing may start.
-- ---------------------------------------------------------------------------
create or replace function public.mark_organisation_billing_notice(
    p_notice_id uuid,
    p_state     text,
    p_error     text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_state text;
begin
    -- 'delivered' is NOT in this list, and its absence is load-bearing; see the header.
    if p_state not in ('sent', 'failed', 'pending') then
        raise exception 'mark_organisation_billing_notice: unsupported state %', p_state;
    end if;

    update public.organisation_billing_notice
       set email_state = case
               when p_state = 'pending' and email_attempt_count >= 5 then 'failed'
               else p_state
           end,
           email_sent_at    = case when p_state = 'sent' then now() else email_sent_at end,
           email_locked_at  = null,
           email_last_error = case when p_state = 'sent' then null else nullif(p_error, '') end,
           email_available_at = case
               when p_state = 'pending' and email_attempt_count < 5 then
                   now() + (least(60, 5 * greatest(email_attempt_count, 1)) * interval '1 minute')
               else email_available_at
           end
     where id = p_notice_id
       and email_state = 'sending'
     returning email_state into v_state;

    return v_state;
end;
$$;

comment on function public.mark_organisation_billing_notice(uuid, text, text) is
    'A58 - service_role mark for the proof-of-concept warning drain. Marks a claimed warning sent, failed, or pending for bounded retry (five attempts, five minutes per attempt capped at an hour), gated on email_state = ''sending'' so a mark can only land on a row the drain holds. IT CANNOT MARK A WARNING DELIVERED and writes to delivered_at nowhere: ''sent'' means the send call returned, which is a claim about our own outbound leg, and the fail-closed billing gate would be worthless if the mailer could certify its own delivery. That evidence arrives out of band from the provider and lane bounce-ingestion is what ingests it. A warning that exhausts its retries is not a hold - it is simply a row with email_state = ''failed'' and no delivered_at, which the sweep already refuses at the deadline, so exactly one place decides whether billing may start.';

revoke execute on function public.mark_organisation_billing_notice(uuid, text, text) from public, anon, authenticated;
grant  execute on function public.mark_organisation_billing_notice(uuid, text, text) to service_role;
