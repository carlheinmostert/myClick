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
--   THIS IS THE ONLY ERASER IN THE TRANSACTIONAL ENVIRONMENT, and that is deliberate.
--   Removal from an Organisation does NOT erase (ADR-0057 §6): the address is a
--   historical fact about a relationship, and it ends when the person's account ends
--   rather than when one Organisation ejects them. Nothing can re-record afterwards
--   either, because _organisation_contact_email resolves a closed account to NULL.
--
--   IT DOES NOT REACH THE AUDIT ENVIRONMENT, AND THE QUALIFIER ABOVE IS NEW BECAUSE OF
--   A41. "The only eraser" was always a claim about live rows, but while there were two
--   audit logs it was easy to read as a claim about everything. There is one log now
--   (0133), and remove_organisation_member writes a removed member's recorded address
--   onto its audit row so the entry can still name who it was about once the membership
--   row is gone (A29 / ADR-0059). Closing an account does not delete that row.
--
--   That is the founder's settled carve-out, not an oversight: erasure clears the
--   TRANSACTIONAL environment, and the AUDIT environment is retained for child-safety
--   traceability, never used to populate a list and never used to contact anybody
--   (ADR-0057 §8, amended 2026-08-17). A retention period for audit rows carrying an
--   address is OWED and not set; it is backlogged as A42. Until it lands, this function
--   is the answer to "erase my address" for every live surface and is NOT the answer for
--   the audit trail — which is what a POPIA s.24 response has to be told, and why this
--   header says so instead of leaving the stronger reading available.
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
    'data-model.md §7.2 — soft-deletes the caller''s account (30-day window precedes hard-delete; PROTOCOL.md §8.5). ADR-0057: it ALSO erases, immediately, every address an Organisation holds for this account, because the hard-delete sweep that window refers to has never been built. The membership rows survive: belonging is the Organisation''s record, the address is the account holder''s. IT IS THE ONLY ERASER IN THE TRANSACTIONAL ENVIRONMENT AND REACHES NO FURTHER: since A41 (0133) there is one audit log, and a removed member''s recorded address written onto an organisation.member_removed row (A29 / ADR-0059) is retained under the audit carve-out — erasure clears the transactional environment, the audit environment is kept for child-safety traceability and never used to contact anybody (ADR-0057 §8). A retention period for those rows is owed and not set (A42).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.close_account()                              from public, anon;
grant execute on function public.close_account()                               to authenticated;
