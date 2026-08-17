-- 0130_organisation_invitation_message_and_address_sweep.sql
--
-- TWO THINGS THE INVITATION EMAIL LANE OWED, and one of them is a debt ADR-0058
-- recorded on the day the addressed invitation shipped.
--
--   1. A MESSAGE FROM THE ORGANISATION. An administrator inviting forty parents has
--      something to say that we cannot say for them - which class, which shoot, why
--      the mail arrived today. Until now the only way to say it was a second email
--      from their own address, which is the email nobody sends.
--   2. THE RETENTION SWEEP. ADR-0058 §4 records "Retention of addressee_email is
--      unbounded, and is OWED. Nothing deletes invitations and no sweep nulls the
--      column", and §5 lists the sweep under "what is deliberately not built". This
--      migration is that debt paid.
--
-- Pure DDL plus one cron job, as 0125 and 0127 were. The invite function, the claim,
-- the accept, the members read and the sweep routine itself all live in
-- supabase/schema/functions/ (ADR-0050) and are edited in place there.
--
-- ===========================================================================
-- 1. THE MESSAGE
-- ===========================================================================
-- IT IS PER BATCH, NOT PER ADDRESS (founder decision 2026-08-15). The invite modal
-- already commits to one-choice-for-the-whole-paste for the licence, and a message box
-- per address would turn a pasted class list back into a form to fill in. It is stored
-- on every row of the batch rather than on a batch entity because there is no batch
-- entity: the invitation row is the outbox (0125), and re-send composes for free
-- precisely because the message is already sitting on the row it re-queues.
--
-- FIVE HUNDRED CHARACTERS, AND THE CHECK IS THE ENFORCEMENT. The console counts down
-- beside the box, but a counter is a courtesy: it is the CHECK that makes an oversized
-- message unrepresentable, so a writer skipping the RPC still cannot put a thousand
-- words of school newsletter into a stranger's inbox under our DKIM signature.
--
-- WHAT THE CHECK DELIBERATELY DOES NOT DO IS REFUSE A URL. That refusal is real and it
-- is loud, and it lives in invite_organisation_members_by_email where it can NAME THE
-- OFFENDING TEXT back to the administrator - "we found evil.example in your message" -
-- and tell them what to do about it. A CHECK can only say
-- "organisation_invitation_message_shape", which is a refusal nobody can act on, and
-- the judgement it would have to encode (is `photos.please` a domain or a missing
-- space?) is exactly the judgement that needs a sentence rather than a constraint
-- name. THE GAP IS STATED RATHER THAN HIDDEN: a writer going round the RPC can store a
-- link, and the RPC is the only door the console has.
--
-- ===========================================================================
-- 2. THE SWEEP, AND THE COLUMN THAT STOPS IT BEING SILENT
-- ===========================================================================
-- addressee_email is nulled THIRTY DAYS AFTER THE INVITATION DIED - revoked or expired
-- (founder decision 2026-08-15). A REDEEMED invitation does not wait: accept copies the
-- address onto the membership row with STRONGER provenance ('confirmed', proven to
-- GoTrue), so the invitation's copy is redundant the instant it is redeemed and
-- accept_organisation_invitation nulls it there.
--
-- addressee_email_forgotten_at IS THE WHOLE REASON THIS IS NOT A SILENT DELETION, and
-- it is not a timestamp for the audit's sake. list_organisation_member_rows renders an
-- invitation row's address straight off addressee_email AND selects those rows on
-- `addressee_email is not null`. Null the column with nothing else recorded and the row
-- does not go blank - it VANISHES, silently, from a table an administrator reads to
-- answer "did we ever invite this person". This column is what tells that read the
-- difference between the two states that would otherwise look identical:
--
--     addressee_email null, forgotten_at null  ->  never had an address (a cohort
--                                                  link, or a pre-A20 row). Correctly
--                                                  absent from the Members table.
--     addressee_email null, forgotten_at set   ->  HAD one, and we let it go. The row
--                                                  stays on the Members table and its
--                                                  address cell says so in words.
--
-- That is the same instinct 0112 applied to contact_email_status and 0114 to
-- member_status: escapeHtml(null) renders an empty cell, so every state gets a word.
-- list_organisation_member_rows adds 'address_forgotten' to its address_status
-- vocabulary and the console prints it.
--
-- IT IS A PLAIN UPDATE. No external call, no secret, no crypto - which makes it the
-- simplest job in the repo of this shape and is why it is scheduled the same way as
-- 0050's TTL shred: unschedule-then-schedule, revoked from public/anon/authenticated,
-- daily rather than every five minutes because a thirty-day clock does not need
-- five-minute resolution.
--
-- ===========================================================================
-- 3. THE TWO DROPS
-- ===========================================================================
-- Both functions change shape - invite_organisation_members_by_email gains p_message,
-- claim_organisation_invitation_emails gains invitation_message in its returns table -
-- and Postgres cannot CREATE OR REPLACE through either. Left undropped, the canonical
-- apply would ADD AN OVERLOAD beside the old definition and every existing five-argument
-- call would fail "function is not unique".
--
-- THE ACL IS THE HAZARD, AND THIS REPO HAS THE SCAR. A DROP discards the ACL and a
-- CREATE restores Postgres' default of EXECUTE TO PUBLIC: 0018 lost a grant exactly this
-- way and left create_account ANON-EXECUTABLE FOR FOURTEEN MIGRATIONS. Both canonical
-- files therefore end with an explicit revoke from public/anon and an explicit grant to
-- the one role that should have it, and
-- supabase/tests/0130_invitation_message_and_address_sweep.test.sql ASSERTS those ACLs
-- from pg_proc rather than trusting them. A grant nobody checks is the grant that goes
-- missing. 0127 did this same pair for the same two functions and its test is the
-- template.

-- ---------------------------------------------------------------------------
-- 1. THE MESSAGE COLUMN
-- ---------------------------------------------------------------------------
alter table public.organisation_invitation
    add column if not exists invitation_message text;

-- Length only. See the header for why the URL refusal is NOT here.
--
-- btrim = '' is refused rather than tolerated: an empty message and no message are the
-- same fact, and two spellings of one fact is how a renderer ends up printing an empty
-- "Message from Greenfield Preparatory" heading over nothing. The RPC normalises a blank
-- to NULL; the CHECK is what makes that normalisation the only representable outcome.
do $$
begin
  if not exists (
      select 1 from pg_constraint
       where conname  = 'organisation_invitation_message_shape'
         and conrelid = 'public.organisation_invitation'::regclass
  ) then
    alter table public.organisation_invitation
      add constraint organisation_invitation_message_shape check (
        invitation_message is null
        or (btrim(invitation_message) <> '' and length(invitation_message) <= 500)
      );
  end if;
end $$;

comment on column public.organisation_invitation.invitation_message is
    'A30 (founder decision 2026-08-15) - the administrator''s own words, carried into the invitation email as a block headed "Message from <Organisation>" directly under the lede, above our own description of what myClick is, so the Organisation''s words come before ours. PER BATCH: one message for the whole paste, stored on every row of it, which is also why re-send composes for free - the message is already on the row being re-queued. Capped at 500 characters by organisation_invitation_message_shape, and blank is stored as NULL so there is one spelling of "no message". A MESSAGE CONTAINING A WEB ADDRESS IS REFUSED, loudly, by invite_organisation_members_by_email rather than by a CHECK, because the refusal has to name the offending text back to the administrator and a constraint name cannot. DELIBERATELY NOT RETURNED BY peek_organisation_invitation: that function is anon-executable, so anybody holding a forwarded link could otherwise read what a school wrote to one parent.';

-- ---------------------------------------------------------------------------
-- 2. THE SWEEP
-- ---------------------------------------------------------------------------
alter table public.organisation_invitation
    add column if not exists addressee_email_forgotten_at timestamptz;

comment on column public.organisation_invitation.addressee_email_forgotten_at is
    'A30 - when this invitation''s addressee_email was let go. Set by _sweep_dead_organisation_invitation_addresses thirty days after the invitation was revoked or expired, and by accept_organisation_invitation the moment it is redeemed (accept copies the address onto the membership row with stronger provenance, so the invitation''s copy is redundant immediately). IT IS WHAT STOPS THE SWEEP BEING SILENT: list_organisation_member_rows selects invitation rows on addressee_email being present, so a bare null would make a swept row VANISH from the Members table with nothing said. This column distinguishes "never had an address" (a cohort link - correctly absent) from "had one and we let it go" (still listed, address_status = ''address_forgotten''). NULL on a row that still has an address, and on one that never had one.';

comment on column public.organisation_invitation.addressee_email is
    'Register decision 3 (2026-08-06) - the address this invitation was sent to, normalised to the same form as organisation_membership.contact_email. NULL means either the unaddressed COHORT LINK (still a bearer credential, still supported for the forwarding case) or an address that has been SWEPT - read addressee_email_forgotten_at to tell those two apart. When it is set the invitation stops being a bearer token: accept_organisation_invitation refuses it unless the caller''s own GoTrue-confirmed address matches, so forwarding the link achieves nothing. The refusal never echoes this value back - echoing it would tell any link-holder which address was invited, which is the forwarding resistance this column buys. RETENTION IS NO LONGER UNBOUNDED (A30, 2026-08-15, paying ADR-0058 §4/§5): redemption nulls it at accept time, and _sweep_dead_organisation_invitation_addresses nulls it thirty days after a revoked or expired invitation died.';

-- The sweep's own index. Without it the daily job seq-scans every invitation ever
-- minted to find the handful that came of age today. Partial on the two facts the
-- predicate turns on, so it stays small: rows that still hold an address and have not
-- already been swept.
create index if not exists organisation_invitation_address_sweep_idx
    on public.organisation_invitation (revoked_at, expiry)
    where addressee_email is not null
      and addressee_email_forgotten_at is null;

-- Schedule it. The routine itself is a canonical function file (ADR-0050);
-- cron.schedule stores the command as TEXT, so this does not require the function to
-- exist yet - migrations apply before the canonical function set, exactly as 0125's
-- drain dispatcher does. Idempotent: unschedule any prior copy of the same job name
-- first, then (re)schedule.
--
-- 03:20 UTC daily. A thirty-day clock does not need five-minute resolution, and an
-- off-peak hour keeps a table-wide update away from the moment a school is inviting a
-- class list.
do $cron$
begin
  perform cron.unschedule(jobid)
  from cron.job
  where jobname = 'sweep-dead-organisation-invitation-addresses-daily';

  perform cron.schedule(
    'sweep-dead-organisation-invitation-addresses-daily',
    '20 3 * * *',
    $job$select public._sweep_dead_organisation_invitation_addresses();$job$
  );
end
$cron$;

-- ---------------------------------------------------------------------------
-- 3. THE TWO DROPS. See the header on the ACL. The canonical files re-grant explicitly
-- and 0130's test asserts the result, because this is the one act in this repo with a
-- fourteen-migration scar behind it.
--
-- `if exists` matters for the from-zero CI replay: neither function is created by any
-- migration, so on a cold chain there is nothing here to drop and this is a no-op.
--
-- The signatures named are the ONES 0127 LEFT BEHIND, five arguments and not four. A
-- drop naming the pre-A28 shape would match nothing, succeed silently on `if exists`,
-- and leave the old five-argument definition standing beside the new six-argument one.
-- ---------------------------------------------------------------------------
drop function if exists public.invite_organisation_members_by_email(
    uuid, text[], public.organisation_role, timestamptz, public.licence_product);

drop function if exists public.claim_organisation_invitation_emails(integer);
