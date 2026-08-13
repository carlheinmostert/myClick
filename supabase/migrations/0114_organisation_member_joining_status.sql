-- 0114_organisation_member_joining_status.sql
--
-- Register decision 3 (2026-08-06), the half of it that was never built: AN
-- ADDRESSED INVITATION STOPS BEING A BEARER TOKEN. An invitation may now name the
-- address it was sent to, and accept_organisation_invitation refuses it to anybody
-- whose own GoTrue-confirmed address does not match. Forwarding the link then does
-- nothing, which is the whole point.
--
-- THE UNADDRESSED COHORT LINK REMAINS AND IS NOT DELETED. It is a genuinely
-- different object: it names nobody, it IS a bearer credential, it is reusable, and
-- it exists for the forwarding case the register kept it for — one link to four
-- hundred parents, a class rep passing it on, a school newsletter. After this
-- migration the two are distinguishable by one column, and
-- list_organisation_invitations narrows to `addressee_email is null` so the one
-- surface that still renders a live bearer credential is the one still labelled as
-- such.
--
-- Pure DDL on an existing table. This file calls no function of any kind, so a
-- from-zero replay cannot trip over a canonical helper that does not exist yet.
--
-- ===========================================================================
-- WHAT THIS FILE DELIBERATELY DOES NOT ADD, each with its reason
-- ===========================================================================
--
-- NO STATUS COLUMN, despite the ordinal's title. Every state in the joining ladder
-- except the addressee itself is derivable from columns that already exist:
--
--   Invited              addressee_email is not null and revoked_at is null
--                        and expiry >= now() and used_count = 0
--   Invitation expired    ... and expiry < now()
--   Cancelled            ... and revoked_at is not null
--   Active               organisation_membership.state = 'active'
--   Removed              organisation_membership.state = 'removed'
--
-- A stored status is a SECOND COPY OF A FACT, and this codebase refuses those on
-- principle — ADR-0057 §3 on the snapshot, ADR-0042 on the trial ("there is
-- deliberately no expiry column: two copies of one date is how they come to
-- disagree"). The status is instead a CLOSED SERVER-SIDE VOCABULARY returned by
-- list_organisation_member_rows, exactly the pattern 0112 established with
-- contact_email_status and for the same stated reason: escapeHtml(null) renders a
-- silently blank cell, so an inferred state in the browser is a no-silent-fallback
-- violation.
--
-- NO 'invited' VALUE ADDED TO public.organisation_member_state. 0104's own header
-- gives the reason and it survives this change: an addressed invitation names an
-- ADDRESS, not an ACCOUNT, and organisation_membership.account_id demands an
-- account that may not exist yet. Widening the enum would mean revisiting every
-- `state = 'active'` predicate across the whole organisation function surface.
--
-- NO addressee_account_id. A resolved account id would be a second identity carrier
-- that the accept guard must not use anyway: the guard compares the CALLER'S OWN
-- CONFIRMED ADDRESS, because proving control of the address is the entire security
-- property being bought. One holder, one comparison.
--
-- NO PARTIAL UNIQUE INDEX on (organisation_id, addressee_email). A predicate
-- including `expiry >= now()` is not IMMUTABLE and Postgres refuses it; one
-- omitting expiry would block re-inviting after an expiry, which is the commonest
-- legitimate second invitation. The duplicate check is serialised instead by the
-- organisation row lock inside invite_organisation_members_by_email — the same
-- check-then-write idiom remove_organisation_member and set_organisation_role
-- already use.
-- ===========================================================================

alter table public.organisation_invitation
    add column if not exists addressee_email text;

do $$
begin
  -- THE SAME NORMAL FORM AS organisation_membership_contact_email_shape (0112), and
  -- for the same reason: _organisation_contact_email normalises with lower(btrim())
  -- before it returns, so an un-normalised addressee would never compare equal at
  -- accept time and the invitation would be dead on arrival with no error anywhere.
  -- Deliberately NOT RFC 5322: the only job is to refuse a value that could never be
  -- an address. A stricter pattern would refuse a deliverable one.
  if not exists (select 1 from pg_constraint
                  where conname  = 'organisation_invitation_addressee_shape'
                    and conrelid = 'public.organisation_invitation'::regclass) then
    alter table public.organisation_invitation
      add constraint organisation_invitation_addressee_shape check (
        addressee_email is null
        or (addressee_email = lower(btrim(addressee_email))
            and addressee_email ~ '^[^[:space:]@]+@[^[:space:]@]+$'
            and length(addressee_email) <= 320)
      );
  end if;

  -- A multi-use addressed invitation is a contradiction in terms: it names one
  -- person and only that person can redeem it. Enforced on the TABLE rather than
  -- only in the minting function, so the next writer inherits it without reading
  -- anything.
  if not exists (select 1 from pg_constraint
                  where conname  = 'organisation_invitation_addressed_single_use'
                    and conrelid = 'public.organisation_invitation'::regclass) then
    alter table public.organisation_invitation
      add constraint organisation_invitation_addressed_single_use check (
        addressee_email is null or max_uses = 1
      );
  end if;
end $$;

create index if not exists organisation_invitation_addressee_idx
    on public.organisation_invitation (organisation_id, addressee_email)
    where addressee_email is not null;

comment on column public.organisation_invitation.addressee_email is
    'Register decision 3 (2026-08-06) — the address this invitation was sent to, normalised to the same form as organisation_membership.contact_email. NULL means the unaddressed COHORT LINK, which is still a bearer credential and is still supported for the forwarding case. When it is set the invitation stops being a bearer token: accept_organisation_invitation refuses it unless the caller''s own GoTrue-confirmed address matches, so forwarding the link achieves nothing. The refusal never echoes this value back — echoing it would tell any link-holder which address was invited, which is the forwarding resistance this column buys. RETENTION IS CURRENTLY UNBOUNDED: nothing deletes invitations and no sweep nulls this column; the exposure is bounded meanwhile by the 14-day default expiry, and the debt is recorded in ADR-0058.';

comment on table public.organisation_invitation is
    'ADR-0055 / register decision 3 — durable, revocable, redemption-tracked organisation invitation. TWO KINDS, distinguished by addressee_email. An ADDRESSED invitation names the address it was sent to, is forced single-use, and is not a bearer token: only the account that can prove control of that address may redeem it. An UNADDRESSED COHORT LINK names nobody, may be reusable, and possession IS the whole of the authorisation — kept deliberately for the forwarding case (one link to a class list). Binding still happens at accept time from auth.uid(), so somebody with no account when the link was sent can register and then present it. Deny-all RLS, RPC-only access.';
