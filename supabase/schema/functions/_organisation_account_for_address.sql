-- public._organisation_account_for_address
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_account_for_address(email) -> account id, or NULL
--
-- THE REVERSE OF _organisation_contact_email, AND THE SECOND PLACE THE ORGANISATION
-- SURFACE READS auth.users. That matters enough to say twice: 0112's header claims
-- _organisation_contact_email is "THE ONLY PLACE THE ORGANISATION SURFACE READS
-- auth.users", and ADR-0057 §10 enumerates the carriers of that claim. This function
-- falsifies both, deliberately and with the amendment shipping alongside it in
-- ADR-0058, because ADR-0057 §10's own instruction was that the next
-- posture-cracking change should start from a fresh sweep rather than a remembered
-- list.
--
-- WHY IT EXISTS AT ALL. invite_organisation_members_by_email must answer, per
-- address, "is there already a myClick account here, and is it already a member?"
-- Without it an administrator can mint an invitation for an address that belongs to
-- nobody, and the recipient dead-ends: the console's only sign-in rail is a passkey,
-- a passkey can only be registered onto an existing session, and there is no signup
-- on that page. Dead-ending a parent is worse than telling the administrator the
-- truth, so the truth is what this returns.
--
-- IT ENFORCES EXACTLY THE SAME ADMISSIBILITY RULE AS _organisation_contact_email,
-- IN THE OTHER DIRECTION, so the two surfaces cannot come to disagree about which
-- addresses are usable: normalised with lower(btrim()), the address must be
-- CONFIRMED and non-empty, and the account must be OPEN. An unconfirmed address
-- resolves to nobody here for the same reason it records nothing there — ADR-0046
-- §2.2.
--
-- THE ::text CAST IS LOAD-BEARING, and the failure mode is silent-green.
-- auth.users.email is `character varying` while p_email is `text`; without the cast
-- the comparison still works but the normalisation does not round-trip the way the
-- shape CHECK on organisation_invitation.addressee_email expects.
-- _organisation_contact_email and get_click_member_verified_emails both carry the
-- same warning.
--
-- IT RETURNS NULL AND NEVER RAISES. "No account here" is an ordinary, permanent
-- state and the caller turns it into one row of an outcome list, not an aborted
-- batch.
--
-- SECURITY INVOKER, DELIBERATELY, matching _organisation_contact_email and
-- _signup_trial_window. Every caller is SECURITY DEFINER owned by postgres, so the
-- nested read of auth.users succeeds and no client role needs EXECUTE. That is also
-- the fail-closed margin: if this grant ever leaked, an invoker-rights function
-- would run as that role and FAIL on auth.users rather than let anybody enumerate
-- accounts by address.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_account_for_address(p_email text)
returns uuid
language sql
stable
set search_path = ''
as $$
    select a.id
      from auth.users u
      join public.account a on a.id = u.id
     where lower(btrim(u.email::text)) = lower(btrim(p_email))
       and a.closed_at is null
       and u.email is not null
       and u.email_confirmed_at is not null
       and btrim(u.email::text) <> ''
     limit 1;
$$;

comment on function public._organisation_account_for_address(text) is
    'ADR-0057 / ADR-0058 — resolves a normalised address to the account that holds it, for a CONFIRMED address on an OPEN account only. The exact reverse of _organisation_contact_email and the SECOND place the Organisation surface reads auth.users, which is a deliberate widening recorded in ADR-0058. Returns NULL and never raises: having no account at an address is an ordinary state, and the caller reports it per address rather than failing a batch. Internal: security invoker, granted to nobody.';

-- EXECUTE posture. Internal helper; no caller needs it.
revoke all on function public._organisation_account_for_address(text) from public, anon, authenticated;
