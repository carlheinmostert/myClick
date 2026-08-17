-- 0127_organisation_invitation_carries_its_licence.sql
--
-- A28 (founder decision 2026-08-14). AN INVITATION CARRIES THE LICENCE IT PROMISES.
--
-- THE DEFECT THIS PAYS OFF. invite_organisation_members_by_email took no product,
-- so it minted the invitation, set email_state = 'pending' and kicked the drain in
-- one transaction — and set_organisation_invitation_licence, the only thing that
-- could reserve a seat, was reachable only from the Members row AFTERWARDS. The
-- email was therefore licence-less BY CONSTRUCTION, every single time, and the copy
-- hedged accordingly ("Your licence, if they held one for you..."). A28 moves the
-- reservation INTO the mint so the seat is taken before the mail is queued.
--
-- Pure DDL, as 0125 was. The invite function, the claim, the members read and the
-- shared seat pick all live in supabase/schema/functions/ (ADR-0050) and are edited
-- in place there. This file owns three things and nothing else:
--
--   1. THE TWO DROPS. Both functions change shape — invite_organisation_members_by_email
--      gains p_product, claim_organisation_invitation_emails gains held_product in its
--      returns table — and Postgres cannot CREATE OR REPLACE through either. Left
--      undropped, the canonical apply would ADD AN OVERLOAD beside the old definition
--      and every existing four-argument call would fail "function is not unique".
--
--      THE ACL IS THE HAZARD, AND THIS REPO HAS THE SCAR. A DROP discards the ACL and
--      a CREATE restores Postgres' default of EXECUTE TO PUBLIC: 0018 lost a grant
--      exactly this way and left create_account ANON-EXECUTABLE FOR FOURTEEN
--      MIGRATIONS. Both canonical files therefore end with an explicit revoke from
--      public/anon and an explicit grant to the one role that should have it, and
--      supabase/tests/0127_invitation_carries_its_licence.test.sql ASSERTS those
--      ACLs from pg_proc rather than trusting them. A grant nobody checks is the
--      grant that goes missing.
--
--   2. THE HOLD STATE. 'awaiting_seat' joins pending/sending/sent/failed on
--      organisation_invitation.email_state. Forty addresses pasted against twelve
--      spare photographer seats mints all forty, reserves twelve, and leaves
--      TWENTY-EIGHT MINTED AND UNSENT — never a failed batch, and never a mail
--      promising a licence that was not reserved. The claim only ever picks 'pending'
--      (and stale 'sending'), so the drain skips a held row with no change of its own,
--      and the row goes the moment a seat is reserved for it.
--
--   3. THE PROMISE ITSELF. awaiting_licence_product records WHICH product was asked
--      for and could not be seated. Without it the hold is a fact with no content:
--      the Members table could say "waiting" but not "waiting for what", and nothing
--      would carry the admin's original intent forward to the moment a seat frees up.
--      list_organisation_member_rows derives its two new status words from this
--      column, which is why the column exists rather than a second status column —
--      that function's header is emphatic that nothing about the joining ladder is
--      stored, and this is a stored PROMISE, not a stored status.
--
-- THE PAIRING IS A CHECK, NOT A CONVENTION. A row holding a promised product while
-- its email sits pending would send a mail naming a licence nobody reserved, which is
-- the whole defect coming back through the side door; a row parked in 'awaiting_seat'
-- with no product recorded would be stuck unsent with nothing to wait for. The
-- constraint below makes both unrepresentable.

alter table public.organisation_invitation
    add column if not exists awaiting_licence_product public.licence_product;

-- email_state gains 'awaiting_seat'. Recreated rather than widened: a CHECK cannot be
-- altered in place, and dropping then adding under one lock is atomic to every reader.
do $$
begin
  if exists (
      select 1 from pg_constraint
       where conname  = 'organisation_invitation_email_state_check'
         and conrelid = 'public.organisation_invitation'::regclass
  ) then
    alter table public.organisation_invitation
      drop constraint organisation_invitation_email_state_check;
  end if;

  alter table public.organisation_invitation
    add constraint organisation_invitation_email_state_check check (
      email_state is null
      or email_state in ('pending', 'sending', 'sent', 'failed', 'awaiting_seat')
    );
end $$;

-- The pairing. coalesce(...) is load-bearing: `null = 'awaiting_seat'` is NULL, and a
-- CHECK passes on NULL, so the pre-A20 rows that carry no email_state at all would
-- slip through the equality untested in both directions.
do $$
begin
  if not exists (
      select 1 from pg_constraint
       where conname  = 'organisation_invitation_awaiting_seat_pairing_check'
         and conrelid = 'public.organisation_invitation'::regclass
  ) then
    alter table public.organisation_invitation
      add constraint organisation_invitation_awaiting_seat_pairing_check check (
        (coalesce(email_state, '') = 'awaiting_seat') = (awaiting_licence_product is not null)
      );
  end if;
end $$;

-- Held rows are claimed by nothing, so they must not sit in the pending index and
-- they must be findable when a seat frees up. One partial index, mirroring 0125's.
create index if not exists organisation_invitation_awaiting_seat_idx
    on public.organisation_invitation (organisation_id, awaiting_licence_product, created_at)
    where email_state = 'awaiting_seat';

comment on column public.organisation_invitation.awaiting_licence_product is
    'A28 — the licence this invitation was minted PROMISING, when no seat of that product could be reserved at mint time. Non-null exactly when email_state = ''awaiting_seat'' (enforced by organisation_invitation_awaiting_seat_pairing_check). Cleared the moment set_organisation_invitation_licence reserves a seat (or releases the promise to None), which is also when the email is released to ''pending''.';

comment on column public.organisation_invitation.email_state is
    'A20 / A28 — delivery state for the invitation email hung on this row. NULL means no email is owed (pre-A20 rows, or an unaddressed cohort link). pending/sending/sent/failed mirror account_notice_delivery. A28 adds ''awaiting_seat'': the invitation was minted promising a licence that had no spare seat, so it is deliberately UNSENT and the drain skips it — never a mail promising a licence that was not reserved. Recipient is addressee_email; there is deliberately no second address column.';

-- ---------------------------------------------------------------------------
-- THE TWO DROPS. See the header on the ACL. The canonical files re-grant explicitly
-- and 0127's test asserts the result, because this is the one act in this repo with
-- a fourteen-migration scar behind it.
--
-- `if exists` matters for the from-zero CI replay: neither function is created by any
-- migration, so on a cold chain there is nothing here to drop and this is a no-op.
-- ---------------------------------------------------------------------------
drop function if exists public.invite_organisation_members_by_email(
    uuid, text[], public.organisation_role, timestamptz);

drop function if exists public.claim_organisation_invitation_emails(integer);
