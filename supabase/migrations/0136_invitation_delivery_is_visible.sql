-- 0136_invitation_delivery_is_visible.sql
--
-- A48 (founder decision 2026-08-19). A FAILED INVITATION MUST BE VISIBLE, AND A BOUNCE
-- MUST BE RECORDED.
--
-- A-T34 proved the reserved-domain guard refuses an undeliverable address before a
-- request is shaped. It proved nothing about the rows that get PAST that guard and fail
-- afterwards, because list_organisation_member_rows has no branch on email_state at all:
-- a failed invitation falls through to 'awaiting_email_verification' and renders
-- identically to a healthy one. An administrator who mistypes an address sees "Invited"
-- forever and the reason is unreachable from the console -- no RPC exposes
-- email_last_error and web/console/views.js contains neither field name.
--
-- ===========================================================================
-- THE PROBE CAME FIRST, AND IT DECIDED THE SCHEMA (2026-08-19)
-- ===========================================================================
-- The columns below are not a guess at what Resend might offer. They are what the live
-- account actually returns, established before any of this was designed:
--
--   SEND RESPONSE. POST /emails returns exactly ONE field, `{ "id": "<uuid>" }`.
--   Nothing else. _shared/email.ts discarded the whole body, so there was NO KEY AT ALL
--   on this row -- a bounce arriving later had nothing to join back to.
--
--   BOUNCE WEBHOOK. `email.bounced` carries data.email_id -- THE SAME UUID -- plus
--   data.to[], and a data.bounce object of { type, subType, message } where type is
--   'Permanent' or 'Transient'.
--
--   THE ACCOUNT ALREADY HOLDS BOUNCES. Sends to @example.test on 2026-08-15 and
--   2026-08-17 are sitting in Resend marked `bounced` right now. This is not a
--   hypothetical failure being designed for; it is a failure that already happened and
--   that the console could not show. (Those particular addresses would be refused at the
--   builder today -- they are what A-T34 shipped for -- which is precisely why the
--   REMAINING bounce surface is the one that gets past the guard: a real domain that
--   rejects the mailbox.)
--
--   ZERO WEBHOOKS ARE CONFIGURED. Greenfield, not a broken pipe.
--
-- ===========================================================================
-- WHY THE PROVIDER ID IS THE JOIN AND THE ADDRESS IS NOT
-- ===========================================================================
-- The webhook's only other candidate key is data.to[]. An address is NOT unique on this
-- table: one Organisation may invite the same address twice, and two Organisations may
-- invite it independently. Joining on it would attach a bounce to the wrong invitation
-- as soon as either happens, and would do it silently. email_provider_message_id is
-- unique per send, which is why it is stored and why the index below is UNIQUE: two rows
-- claiming one Resend id is a defect, and a unique index is how it fails loud instead of
-- picking one.
--
-- ===========================================================================
-- A BOUNCE IS NOT A SEND FAILURE, AND email_state IS DELIBERATELY LEFT ALONE
-- ===========================================================================
-- These are two different facts and they are stored in two different places:
--
--   email_state = 'failed'   the send never got out. The builder refused it, or Resend
--                            rejected it and the bounded retry ran out. email_last_error
--                            says which.
--   email_bounced_at set     the send DID get out -- Resend accepted it, the row is
--                            'sent' -- and the receiving mail server rejected it
--                            afterwards, minutes or hours later.
--
-- Collapsing the second into email_state = 'failed' would be wrong twice over. It would
-- claim we never sent something we did send, and it would re-arm the drain: 'failed' is
-- not claimable, but any future repair that re-queues failed rows would silently re-mail
-- a bounce that a human is meant to look at. Carl's rule (A48) is that a bounce WARNS
-- and does not block -- most bounces are transient, a full mailbox or a mail server
-- misconfigured for a week, and blocking strands a real parent behind a machine's
-- judgement. The never-deliverable case is already refused at the builder.
--
-- ===========================================================================
-- email_delivered_at EXISTS BECAUSE 'sent' IS NOT 'DELIVERED', AND A58 NEEDS THE
-- DIFFERENCE
-- ===========================================================================
-- 'sent' means Resend's API accepted the request. It is not evidence that anything
-- reached anybody. A58's billing rule is fail-closed on delivery -- billing may not start
-- unless a warning was PROVABLY delivered -- and 'the API returned 200' will not carry
-- that weight. The `email.delivered` webhook is the only thing that will, so the same
-- endpoint records it and this column is where the proof lands. Nothing reads it yet;
-- it is written now because the webhook that carries it is being built now, and adding
-- the send-side plumbing later would mean a second migration and a period where the
-- evidence for a shipped billing rule did not exist.
--
-- Pure DDL plus one drop. The RPCs live in supabase/schema/functions/ (ADR-0050).

-- ---------------------------------------------------------------------------
-- 1. THE COLUMNS
-- ---------------------------------------------------------------------------
alter table public.organisation_invitation
    add column if not exists email_provider_message_id text,
    add column if not exists email_delivered_at        timestamptz,
    add column if not exists email_bounced_at          timestamptz,
    add column if not exists email_bounce_kind         text,
    add column if not exists email_bounce_detail       text;

-- Resend says 'Permanent' / 'Transient'; we store them lowercased, because every other
-- closed vocabulary on this schema is lowercase and a reader should not have to remember
-- which one borrowed a vendor's capitalisation. 'unknown' is a real arm and not a
-- fallback: a bounce whose type Resend has not named is still a bounce that happened,
-- and refusing to record it would lose the fact to protect the vocabulary.
do $$
begin
  if not exists (
      select 1 from pg_constraint
       where conname  = 'organisation_invitation_email_bounce_kind_check'
         and conrelid = 'public.organisation_invitation'::regclass
  ) then
    alter table public.organisation_invitation
      add constraint organisation_invitation_email_bounce_kind_check check (
        email_bounce_kind is null
        or email_bounce_kind in ('permanent', 'transient', 'unknown')
      );
  end if;
end $$;

-- A bounce kind with no bounce, or a bounce with no kind, is a half-written row that the
-- console would render as a state nobody chose. The pair moves together or not at all.
do $$
begin
  if not exists (
      select 1 from pg_constraint
       where conname  = 'organisation_invitation_email_bounce_pair_check'
         and conrelid = 'public.organisation_invitation'::regclass
  ) then
    alter table public.organisation_invitation
      add constraint organisation_invitation_email_bounce_pair_check check (
        (email_bounced_at is null and email_bounce_kind is null)
        or (email_bounced_at is not null and email_bounce_kind is not null)
      );
  end if;
end $$;

-- THE WEBHOOK'S ONLY LOOKUP, and the uniqueness that makes the join sound. Partial, so
-- the hundreds of rows that predate this wave (and every row still queued) cost nothing.
create unique index if not exists organisation_invitation_email_provider_message_id_idx
    on public.organisation_invitation (email_provider_message_id)
    where email_provider_message_id is not null;

comment on column public.organisation_invitation.email_provider_message_id is
    'A48 - the id Resend returned from POST /emails for the most recent send of this invitation. THE ONLY JOIN a delivery webhook has back to this row: email.bounced carries data.email_id and it is this value. Deliberately overwritten by a re-send, because a bounce belongs to the attempt it names and the newest attempt is the one an administrator is waiting on. NULL means either nothing has been sent yet or the send predates A48.';

comment on column public.organisation_invitation.email_delivered_at is
    'A48 - when Resend told us the receiving mail server ACCEPTED this invitation (the email.delivered webhook). This, and not email_sent_at, is evidence of delivery: email_sent_at only records that Resend''s API took the request. A58''s fail-closed billing rule needs the former.';

comment on column public.organisation_invitation.email_bounced_at is
    'A48 - when a delivery webhook told us the receiving mail server REJECTED this invitation. Set once and never overwritten by a repeat webhook, so the audit row written alongside it cannot be duplicated by a redelivery. email_state stays ''sent'', because it was: a bounce is a fact about what happened after the send, not a claim that the send did not happen.';

comment on column public.organisation_invitation.email_bounce_kind is
    'A48 - ''permanent'' (the address is wrong or gone), ''transient'' (a full mailbox, a mail server having a bad week) or ''unknown'', lowercased from Resend''s bounce.type. It WARNS and never blocks: a re-send stays available on a permanent bounce too, because the never-deliverable case is already refused at the builder (A-T34) and everything reaching here is a judgement an administrator is better placed to make than we are.';

comment on column public.organisation_invitation.email_bounce_detail is
    'A48 - the receiving server''s reason, as Resend worded it, shown to the administrator behind the Status word. Stored on the invitation and NOT copied onto the audit row: the audit row points at this invitation instead, so the retention sweep that forgets addressee_email thirty days after a dead invitation (ADR-0058 section 4) is not quietly defeated by a second copy in a log nothing erases.';

-- ---------------------------------------------------------------------------
-- 2. THE DROPS. Two return-shape changes, and the ACL scar behind them.
-- ---------------------------------------------------------------------------
-- Both functions below change signature, and neither can be done with `create or
-- replace`. mark_organisation_invitation_email gains a fourth argument: replace would
-- CREATE A SECOND FUNCTION beside the old three-argument one, and a three-argument call
-- would then match both candidates and fail as ambiguous at the worst possible moment --
-- inside the dispatcher, after a real email has already gone out.
-- list_organisation_member_rows gains two columns on its RETURNS TABLE, which Postgres
-- refuses to replace outright.
--
-- A DROP DISCARDS THE ACL and the CREATE restores Postgres' default of EXECUTE TO PUBLIC.
-- That is not a theoretical risk here: 0018 lost a grant exactly that way and left
-- create_account anon-executable for fourteen migrations. The canonical files re-grant
-- explicitly -- list_organisation_member_rows to authenticated only, the mark to
-- service_role only -- and supabase/tests/0136_invitation_delivery_is_visible.test.sql
-- asserts both results from pg_proc rather than trusting them, exactly as 0130's test
-- does.
--
-- `if exists` matters for the from-zero CI replay: neither function is created by any
-- migration, so on a cold chain there is nothing here to drop and this is a no-op.
drop function if exists public.mark_organisation_invitation_email(uuid, text, text);

drop function if exists public.list_organisation_member_rows(uuid);
