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
--
-- A28 — held_product. THE MAILER COULD NOT SEE THE LICENCE, so the copy could only
-- hedge: "Your licence, if they held one for you, becomes active when you accept."
-- The seat is now reserved inside the mint, in the same transaction, so by the time a
-- row is claimable the answer exists — and this is the only channel the edge function
-- has. Returning it is what lets the email NAME the licence and say the Organisation
-- is covering it.
--
-- IT IS READ OFF THE LICENCE, NOT OFF THE INVITATION, because the licence row is the
-- fact. A promised-but-unseated invitation carries awaiting_licence_product and is in
-- 'awaiting_seat', which this claim never picks up — so a row reaching the mailer with
-- a NULL held_product genuinely has no seat behind it, and the copy that names none is
-- the honest one. That is a real state and not a defect: an administrator may set an
-- invited row's licence to None from the Members table.
--
-- NO LIVENESS GATE ON THE JOIN, deliberately. A reservation can only be stale if its
-- invitation is dead, and every dead shape is already answered above with an
-- undeliverable_reason, so no mail goes. Gating it here would be a second copy of the
-- liveness rule with nothing riding on it.
--
-- A30 — invitation_message. THE ADMINISTRATOR'S OWN WORDS, written onto the invitation
-- row by the mint and handed to the mailer here, because this claim is the only channel
-- the edge function has. Nothing is interpreted on the way: it is stored as typed,
-- returned as stored, and escaped exactly once at the point it becomes HTML.
--
-- IT IS RETURNED HERE AND NOWHERE ELSE THAT AN OUTSIDER CAN REACH.
-- peek_organisation_invitation deliberately does NOT carry it: that function is
-- ANON-EXECUTABLE, so anybody who was ever forwarded a link could otherwise read what a
-- school wrote to one parent. The message goes to the addressee's inbox and stops there.
--
-- A RECLAIMED ROW COMPOSES THE SAME MESSAGE, and so does a re-send: both re-read this
-- row, and the words are on it. That is the whole reason the message is stored per
-- invitation rather than against a batch.
--
-- THE RETURNS TABLE CHANGED TWICE, SO 0127 AND THEN 0130 DROPPED THE OLD FUNCTION AND
-- THIS FILE RE-GRANTS. A DROP discards the ACL and the CREATE restores Postgres' default
-- of EXECUTE TO PUBLIC; 0018 lost a grant exactly that way and left create_account
-- anon-executable for fourteen migrations. This claim is SERVICE-ROLE ONLY — it hands out
-- recipient addresses, and now an administrator's private note as well — so the revoke
-- below names anon AND authenticated, and
-- supabase/tests/0130_invitation_message_and_address_sweep.test.sql asserts the result
-- from pg_proc rather than trusting it, as 0127's test did before it.
-- ---------------------------------------------------------------------------
create or replace function public.claim_organisation_invitation_emails(
    p_limit integer default 50
)
returns table (
    invitation_id        uuid,
    organisation_id      uuid,
    organisation_name    text,
    -- Carried so the sender can refuse to mail a real person on a rig's behalf. Read
    -- here, refused in email-core.mjs beside the reserved-name guard. A missing
    -- organisation reads as false: not a rig.
    organisation_is_test_rig boolean,
    recipient_email      text,
    occurred_at          timestamptz,
    undeliverable_reason text,
    held_product         public.licence_product,
    invitation_message   text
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
                   i.max_uses,
                   i.invitation_message
    )
    select u.id,
           u.organisation_id,
           o.name,
           -- coalesce, not the bare column: o is LEFT joined, so NULL means "no
           -- organisation", which is not "this is a rig".
           coalesce(o.is_test_rig, false),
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
           end,
           l.product,
           -- A30. Returned even on an UNDELIVERABLE row, which costs nothing and is
           -- one fewer conditional: the mailer sends nothing at all when
           -- undeliverable_reason is set, so there is no shape in which a message
           -- reaches an inbox the row could not be delivered to.
           u.invitation_message
      from updated u
      left join public.organisation o on o.id = u.organisation_id
      -- licence_one_seat_per_invitation makes this at most one row per invitation,
      -- so the join cannot multiply the claim.
      left join public.licence l on l.held_for_invitation_id = u.id;
end;
$$;

comment on function public.claim_organisation_invitation_emails(integer) is
    'A20 / A28 / A30 — service-role claim for the organisation-invitation email drain. Locks pending (and stale sending) invitation rows, returns the Organisation name, addressee_email, the licence product actually held for that invitation AND the administrator''s own message, and surfaces undeliverable_reason for cancelled/expired/redeemed/blank rows rather than skipping them. A28 added held_product because the mailer was blind to the seat and the copy could therefore only hedge; it is read off the LICENCE row, so a NULL means no seat is held and the copy that names none is the honest one. A30 added invitation_message, which is stored on the invitation row by the mint and is why re-send and a crash-window reclaim both compose the same mail; it is deliberately NOT returned by peek_organisation_invitation, which is anon-executable, so a forwarded link discloses nothing an administrator wrote. Rows held back for want of a seat sit in email_state = ''awaiting_seat'' and are never claimed, so a claimed row is always one this function can tell the truth about.';

revoke execute on function public.claim_organisation_invitation_emails(integer) from public, anon, authenticated;
grant execute on function public.claim_organisation_invitation_emails(integer) to service_role;
