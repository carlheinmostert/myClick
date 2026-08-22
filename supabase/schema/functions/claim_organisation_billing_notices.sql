-- public.claim_organisation_billing_notices
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- claim_organisation_billing_notices(limit)
--   -> the proof-of-concept warnings a mailer should send
--
-- A58. THE SEND SEAM. Same claim shape as claim_organisation_invitation_emails and
-- claim_account_notice_deliveries: `for update skip locked`, pending rows that have come
-- due plus stale `sending` rows reclaimed after fifteen minutes, a bounded limit, and
-- service_role only.
--
-- ---------------------------------------------------------------------------
-- THERE IS NO EDGE FUNCTION BEHIND THIS YET, AND THAT IS SAID RATHER THAN IMPLIED
-- ---------------------------------------------------------------------------
-- send-organisation-invitations and send-account-notices are the two mailers this repo
-- already runs. A third - send-organisation-billing-notices - is what would drain this
-- outbox, and it is deliberately not in this lane: it is a deployable that needs a review
-- of the copy a school receives when it is told it is about to be charged, and inventing
-- that copy inside a schema change is the wrong order.
--
-- Until it lands, warnings are COMPOSED and QUEUED and nothing sends them. Combined with
-- the delivery gate (which lane bounce-ingestion owns), that means no deadline ever starts
-- billing on its own today. Both halves are stated in 0137's header; neither is a defect,
-- and neither is hidden behind an optimistic function that reports success.
--
-- ---------------------------------------------------------------------------
-- UNDELIVERABLE ROWS ARE RETURNED WITH A REASON, NOT SKIPPED
-- ---------------------------------------------------------------------------
-- A20's claim established this and the reasoning carries: a row that can never be sent
-- must be CLAIMED so the mailer can mark it failed, or it sits pending forever and the
-- outbox grows a permanent tail nobody is looking at. Four ways a queued warning stops
-- being sendable between the sweep composing it and the mailer picking it up:
--
--   1. THE ORGANISATION IS NO LONGER ACTIVE. The sweep skips those; a warning composed
--      before a suspension must not go out after it.
--   2. THE ORGANISATION IS NO LONGER EXEMPT. Billing has already started - by conversion
--      or by an operator - so a warning saying it is about to would be wrong on the facts.
--   3. THE DEADLINE MOVED. This is the important one. The row names the date it was
--      composed for, and if organisation.billing_starts_on is no longer that date then the
--      warning would tell a school a deadline that is not theirs. It is refused rather
--      than rewritten: the sweep has already composed fresh warnings for the new date, and
--      rewriting this one would destroy the record of what was said about the old.
--   4. THE ADDRESS WENT BLANK on the Organisation after composition. The snapshot on the
--      row is still the address the warning was addressed to, so this one is NOT refused -
--      recipient_email is what the mailer uses and it is non-blank by CHECK. Listed here
--      only to say it was considered and is not a case.
--
-- THE RECIPIENT IS THE ROW'S OWN SNAPSHOT, never a fresh read of organisation.billing_email.
-- A bounce has to be attributable to the address that received the mail, including after
-- somebody changes the billing address in response to that bounce.
--
-- IT NAMES NO PERSON (ADR-0056). The Organisation, the date and the money; nothing about
-- who set the terms.
-- ---------------------------------------------------------------------------
create or replace function public.claim_organisation_billing_notices(
    p_limit integer default 50
)
returns table (
    notice_id            uuid,
    organisation_id      uuid,
    organisation_name    text,
    recipient_email      text,
    notice_kind          text,
    billing_starts_on    date,
    charge_summary       jsonb,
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
        select n.id
          from public.organisation_billing_notice n
         where (
                (n.email_state = 'pending' and n.email_available_at <= now())
                or (n.email_state = 'sending' and n.email_locked_at < now() - interval '15 minutes')
         )
         order by n.created_at
         limit greatest(1, least(coalesce(p_limit, 50), 100))
         for update skip locked
    ),
    updated as (
        update public.organisation_billing_notice n
           set email_state         = 'sending',
               email_locked_at     = now(),
               email_attempt_count = n.email_attempt_count + 1
          from claimed
         where n.id = claimed.id
         returning n.id,
                   n.organisation_id,
                   n.recipient_email,
                   n.notice_kind,
                   n.billing_starts_on,
                   n.charge_summary,
                   n.email_occurred_at
    )
    select u.id,
           u.organisation_id,
           o.name,
           u.recipient_email,
           u.notice_kind,
           u.billing_starts_on,
           u.charge_summary,
           u.email_occurred_at,
           case
               when o.id is null or o.state is distinct from 'active'
                   then 'organisation is missing or not active'
               when not o.billing_exempt
                   then 'billing has already started for this organisation'
               when o.billing_starts_on is distinct from u.billing_starts_on
                   then 'the deadline moved after this warning was composed'
               else null
           end
      from updated u
      left join public.organisation o on o.id = u.organisation_id;
end;
$$;

comment on function public.claim_organisation_billing_notices(integer) is
    'A58 - service_role claim for the proof-of-concept warning outbox. Locks pending (and stale sending) rows in the shape claim_organisation_invitation_emails established, and returns the Organisation name, the address the warning was ADDRESSED TO (the row''s own snapshot, never a fresh read of billing_email, so a bounce stays attributable after somebody changes that address in response to it), the warning kind, the deadline and the frozen charge summary. NO MAILER EXISTS BEHIND THIS YET: send-organisation-billing-notices is deliberately out of this lane, because the copy a school receives when it is told it is about to be charged needs reviewing on its own and not inside a schema change. Until it lands, warnings are composed and queued and nothing sends them - which, with the delivery gate lane bounce-ingestion owns, is why no deadline starts billing on its own today. UNDELIVERABLE ROWS ARE RETURNED WITH A REASON rather than skipped, or they sit pending forever: the Organisation stopped being active, billing already started, or THE DEADLINE MOVED - that last one refused rather than rewritten, because the sweep has already composed fresh warnings for the new date and rewriting this row would destroy the record of what was said about the old one. Names no person (ADR-0056).';

revoke execute on function public.claim_organisation_billing_notices(integer) from public, anon, authenticated;
grant  execute on function public.claim_organisation_billing_notices(integer) to service_role;
