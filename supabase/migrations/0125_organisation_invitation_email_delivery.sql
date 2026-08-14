-- 0125_organisation_invitation_email_delivery.sql
--
-- A20 (founder decision 2026-08-13). INVITATION STARTS THE JOURNEY.
--
-- An address with no myClick account must be invitable. Migration 0105 already
-- said so ("an organisation invitee does NOT need an existing account"); ADR-0058
-- §2.3 later refused those addresses because there was no email rail and no
-- landing page. A20 builds both, so the refusal dies and the delivery state hangs
-- on the invitation row itself — not on account_notice_delivery, which keys on
-- target_account_id and cannot name somebody who does not exist yet.
--
-- THE INVITATION ROW IS THE OUTBOX. ADR-0058 §5 already named this shape; the
-- columns below are that debt paid. Lifecycle mirrors account_notice_delivery
-- (pending / sending / sent / failed) so the Resend drain can claim and mark the
-- same way. The recipient address is organisation_invitation.addressee_email —
-- already stored by 0114 — so this drain does not resolve auth.users and does not
-- invent a second address column.
--
-- NULL email_state MEANS NO EMAIL IS OWED. Unaddressed cohort links (retired by
-- 0123) and any historical addressed invitation minted before this wave stay null
-- so a replay does not suddenly queue four hundred forgotten emails. New addressed
-- mints from invite_organisation_members_by_email set email_state = 'pending'.
--
-- Pure DDL. Claim / mark RPCs and the invite function live in
-- supabase/schema/functions/ (ADR-0050).

alter table public.organisation_invitation
    add column if not exists email_state         text,
    add column if not exists email_attempt_count integer not null default 0,
    add column if not exists email_available_at  timestamptz,
    add column if not exists email_locked_at     timestamptz,
    add column if not exists email_sent_at       timestamptz,
    add column if not exists email_last_error    text,
    add column if not exists email_occurred_at   timestamptz;

do $$
begin
  if not exists (
      select 1 from pg_constraint
       where conname  = 'organisation_invitation_email_state_check'
         and conrelid = 'public.organisation_invitation'::regclass
  ) then
    alter table public.organisation_invitation
      add constraint organisation_invitation_email_state_check check (
        email_state is null
        or email_state in ('pending', 'sending', 'sent', 'failed')
      );
  end if;
end $$;

create index if not exists organisation_invitation_email_pending_idx
    on public.organisation_invitation (email_state, email_available_at, created_at)
    where email_state = 'pending'
      and addressee_email is not null;

comment on column public.organisation_invitation.email_state is
    'A20 — delivery state for the invitation email hung on this row. NULL means no email is owed (pre-A20 rows, or an unaddressed cohort link). pending/sending/sent/failed mirror account_notice_delivery. Recipient is addressee_email; there is deliberately no second address column.';

comment on column public.organisation_invitation.email_occurred_at is
    'A20 — when this invitation became owed an email. Used with the invitation id as the Resend Idempotency-Key (same shape as account_notice_delivery.occurred_at).';

comment on table public.organisation_invitation is
    'ADR-0055 / register decision 3 / A20 — durable, revocable, redemption-tracked organisation invitation. ADDRESSED invitations name addressee_email, are forced single-use, and are not bearer tokens: only the account that can prove control of that address may redeem. A20 mints them for addresses with no myClick account yet and hangs the invitation email on this row (email_state …), drained through Resend (ADR-0056). Binding still happens at accept time from auth.uid(). Deny-all RLS, RPC-only access.';

-- Schedule the drain. Claim/mark/dispatch live in supabase/schema/functions/
-- (ADR-0050); this migration owns only the pg_cron job, same posture as 0110.
-- cron.schedule stores the command as TEXT, so this does not require the
-- dispatcher to exist yet — migrations apply before the canonical function set.
do $cron$
begin
  perform cron.unschedule(jobid)
  from cron.job
  where jobname = 'dispatch-organisation-invitation-emails-every-minute';

  perform cron.schedule(
    'dispatch-organisation-invitation-emails-every-minute',
    '* * * * *',
    $job$select private.dispatch_organisation_invitation_emails_from_cron();$job$
  );
end
$cron$;
