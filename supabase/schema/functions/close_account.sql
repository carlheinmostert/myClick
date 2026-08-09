-- public.close_account
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0006_accounts_persons.sql.
-- True-latest definition taken from 0006_accounts_persons.sql.

-- ---------------------------------------------------------------------------
-- close_account()
--   Soft-deletes for 30 days, then hard-deletes (§7.2, PROTOCOL.md §8.5).
--   This RPC performs the soft-delete (stamps closed_at). The hard-delete after
--   the window is a scheduled job (2c) — out of scope here. Idempotent: a
--   second call leaves the original closed_at in place.
--
--   ADR-0057 — AND IT ERASES ORGANISATION-HELD ADDRESSES NOW, NOT AT THE END OF
--   THE WINDOW. The 30-day hard delete this comment refers to HAS NEVER BEEN
--   BUILT. The cascade is correct — organisation_membership.account_id ->
--   public.account (0104) -> auth.users (0012), both ON DELETE CASCADE — and
--   nothing ever triggers it: staging runs five pg_cron jobs (verified 2026-08-08)
--   and none purges accounts, and no function or job anywhere in the repo deletes
--   an account row — the only textual hit is a commented-out line in a staging
--   demo script. So anything left on a soft-closed row is left there forever, and
--   organisation_membership.contact_email is the first column this schema holds AS
--   a person's contact address and reads as one (account.auth_ref is an
--   authentication identifier and organisation.billing_email is a business
--   address — see 0112's header). It goes now, in the same transaction that stamps
--   closed_at.
--
--   THIS IS THE ONLY ERASER, and that is deliberate. Removal from an Organisation
--   does NOT erase (ADR-0057 §6): the address is a historical fact about a
--   relationship, and it ends when the person's account ends rather than when one
--   Organisation ejects them. Nothing can re-record afterwards either, because
--   _organisation_contact_email resolves a closed account to NULL.
-- ---------------------------------------------------------------------------
create or replace function public.close_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'close_account: no authenticated principal';
    end if;

    update public.account
       set closed_at = now()
     where id = v_account_id
       and closed_at is null;   -- idempotent: do not move an existing closed_at

    -- Deliberately NOT gated on whether the update above matched: a re-close
    -- matches nothing there, and running this regardless repairs a row that
    -- survived an earlier close. Idempotent by the trailing predicate.
    --
    -- The membership ROW is untouched. Whether somebody belongs to an Organisation
    -- is the Organisation's record and an admin still needs to see it in order to
    -- reclaim their seat; the ADDRESS is the account holder's and goes when they
    -- go. That is also why the roster read needs no closed-account filter.
    update public.organisation_membership
       set contact_email             = null,
           contact_email_provenance  = null,
           contact_email_recorded_at = null
     where account_id = v_account_id
       and contact_email is not null;
end;
$$;

comment on function public.close_account() is
    'data-model.md §7.2 — soft-deletes the caller''s account (30-day window precedes hard-delete; PROTOCOL.md §8.5). ADR-0057: it ALSO erases, immediately, every address an Organisation holds for this account, because the hard-delete sweep that window refers to has never been built. The membership rows survive: belonging is the Organisation''s record, the address is the account holder''s.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.close_account()                              from public, anon;
grant execute on function public.close_account()                               to authenticated;
