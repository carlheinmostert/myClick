-- public.claim_organisation_invitation_emails
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- claim_organisation_invitation_emails(limit)
--   -> the rows the send-organisation-invitations edge function should act on
--
-- A20. The invitation row IS the outbox (0125). Same claim shape as
-- claim_account_notice_deliveries: for update skip locked, pending + stale
-- sending reclaim after 15 minutes, bounded limit, service_role only.
--
-- DELIBERATE DIFFERENCES FROM THE ACCOUNT-NOTICE CLAIM:
--
--   1. THE ADDRESS IS ALREADY ON THE ROW. addressee_email is the recipient
--      (0114). There is no auth.users resolve and no undeliverable_reason for
--      "unconfirmed account" — A20 invites bare addresses that have no account
--      yet, so requiring a confirmed auth.users row would refuse the whole
--      journey. A missing or blank addressee_email on a row somehow marked
--      pending is undeliverable and returned with a reason rather than skipped.
--
--   2. IT NEVER NAMES A PERSON (ADR-0056). created_by is on the invitation and
--      is deliberately NOT returned. The email names the Organisation only.
--
--   3. ONLY ADDRESSED, LIVE-ENOUGH ROWS. A revoked or already-redeemed
--      invitation is claimed so it can be marked failed with a reason, rather
--      than left pending forever. Expiry is not a send refusal: the email can
--      still usefully say the invitation has run out, but for v1 we mark those
--      failed too so we never send a dead link.
-- ---------------------------------------------------------------------------
create or replace function public.claim_organisation_invitation_emails(
    p_limit integer default 50
)
returns table (
    invitation_id        uuid,
    organisation_id      uuid,
    organisation_name    text,
    recipient_email      text,
    occurred_at          timestamptz,
    undeliverable_reason text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    return query
    with claimed as (
        select i.id
          from public.organisation_invitation i
         where i.email_state is not null
           and (
                (i.email_state = 'pending' and coalesce(i.email_available_at, i.created_at) <= now())
                or (i.email_state = 'sending' and i.email_locked_at < now() - interval '15 minutes')
           )
         order by i.created_at
         limit greatest(1, least(coalesce(p_limit, 50), 100))
         for update skip locked
    ),
    updated as (
        update public.organisation_invitation i
           set email_state = 'sending',
               email_locked_at = now(),
               email_attempt_count = i.email_attempt_count + 1,
               email_occurred_at = coalesce(i.email_occurred_at, now())
          from claimed
         where i.id = claimed.id
         returning i.id,
                   i.organisation_id,
                   i.addressee_email,
                   i.email_occurred_at,
                   i.revoked_at,
                   i.expiry,
                   i.used_count,
                   i.max_uses
    )
    select u.id,
           u.organisation_id,
           o.name,
           case
               when u.addressee_email is null or btrim(u.addressee_email) = '' then null
               when u.revoked_at is not null then null
               when u.expiry < now() then null
               when u.max_uses is not null and u.used_count >= u.max_uses then null
               else u.addressee_email
           end,
           u.email_occurred_at,
           case
               when u.addressee_email is null or btrim(u.addressee_email) = ''
                   then 'invitation has no addressee address'
               when u.revoked_at is not null
                   then 'invitation was cancelled before the email could be sent'
               when u.expiry < now()
                   then 'invitation expired before the email could be sent'
               when u.max_uses is not null and u.used_count >= u.max_uses
                   then 'invitation was already accepted before the email could be sent'
               when o.id is null or o.state is distinct from 'active'
                   then 'organisation is missing or not active'
               else null
           end
      from updated u
      left join public.organisation o on o.id = u.organisation_id;
end;
$$;

comment on function public.claim_organisation_invitation_emails(integer) is
    'A20 — service-role claim for the organisation-invitation email drain. Locks pending (and stale sending) invitation rows, returns the Organisation name and addressee_email, and surfaces undeliverable_reason for cancelled/expired/redeemed/blank rows rather than skipping them.';

revoke execute on function public.claim_organisation_invitation_emails(integer) from public, anon, authenticated;
grant execute on function public.claim_organisation_invitation_emails(integer) to service_role;
