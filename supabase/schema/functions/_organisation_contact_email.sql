-- public._organisation_contact_email
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_contact_email(account_id) -> text
--
-- THE ONLY PLACE THE ORGANISATION SURFACE READS auth.users. Every write site
-- calls this and none inlines the join, so there is one function to audit rather
-- than a predicate copied four times that drifts on the fifth. After this change
-- the Organisation READ surface touches the auth layer NOWHERE.
--
-- (The 0112 backfill inlines the same predicate, and has to: canonical files are
-- applied AFTER migrations, so this function does not exist at backfill time.
-- Keep the two in step by hand; the predicate is short for that reason.)
--
-- ADR-0046 §2.2's rule, verbatim: an UNCONFIRMED address resolves to NULL. The
-- caller records nothing and the member still joins and still lists. Exclude the
-- VALUE, never the MEMBER. 0081 applies that rule to a read; this applies it to a
-- write, so the two surfaces cannot come to disagree about which addresses are
-- usable.
--
-- IT RETURNS NULL AND NEVER RAISES. Having no recordable address is an ordinary,
-- permanent state. Raising would turn "we could not record an address" into "you
-- could not join", which is the wrong answer to the wrong question.
--
-- A CLOSED account resolves to NULL, so nothing can resurrect an address
-- close_account erased. Every surface that touches an account's identity already
-- refuses one (get_click_member_verified_emails joins `a.closed_at is null`;
-- claim_account_notice_deliveries answers "recipient account is closed").
--
-- NORMALISED HERE so every writer stores the same bytes, and the shape CHECK on
-- the column enforces the same normal form, so a caller that skips this helper
-- fails loud instead of storing a second spelling of one address.
--
-- THE ::text CAST IS LOAD-BEARING. auth.users.email is `character varying` and
-- this declares `text`. Dropping it is a SILENT-GREEN failure: every caller's
-- refusal gates raise before the resolution, so a refusal-only test suite stays
-- green against a function that fails on every allow path.
-- get_click_member_verified_emails carries the same warning.
--
-- SECURITY INVOKER, matching _signup_trial_window: every caller is SECURITY
-- DEFINER owned by postgres, so the nested read of auth.users succeeds and no
-- client role needs EXECUTE. That is also the fail-closed margin — if this grant
-- ever leaked, an invoker-rights function would run as that role and FAIL on
-- auth.users rather than let anyone enumerate an address by uuid.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_contact_email(p_account_id uuid)
returns text
language sql
stable
set search_path = ''
as $$
    select lower(btrim(u.email::text))
      from auth.users u
      join public.account a on a.id = u.id
     where u.id = p_account_id
       and a.closed_at is null
       and u.email is not null
       and u.email_confirmed_at is not null
       and btrim(u.email::text) <> '';
$$;

comment on function public._organisation_contact_email(uuid) is
    'ADR-0057 — resolves an account''s CONFIRMED, normalised address from the auth layer for recording on an organisation_membership row. The ONLY reader of auth.users in the Organisation surface. Returns NULL for an unconfirmed address, an empty one, or a closed account, so the caller records nothing and the member still lists (ADR-0046 §2.2). Internal: no client grant.';

-- EXECUTE posture. Internal helper; no caller needs it.
revoke all on function public._organisation_contact_email(uuid) from public, anon, authenticated;
