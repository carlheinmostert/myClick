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
--   Soft-deletes for 30 days, then hard-deletes (§7.2, PROTOCOL.md §9.5
--   "Account close" — every version of this comment before 0135 cited §8.5,
--   which is "The residual, stated plainly" and is about the capture-time
--   on-disk original).
--   This RPC performs the soft-delete (stamps closed_at). The hard-delete after
--   the window is public.purge_closed_accounts (0135). Idempotent: a
--   second call leaves the original closed_at in place.
--
--   AND CLOSING IS STILL ONE-WAY. Nothing in this schema clears closed_at —
--   there is no reopen_account, no admin path, no RPC anywhere that sets it back
--   to null. PROTOCOL.md §9.5 justifies the 30-day window as allowing "recovery
--   from an accidental or coerced closure"; the window exists, the recovery does
--   not. Now that 0135 exists, that window is the only thing between a mistaken
--   or coerced close and irreversible deletion of a child's face data, which is
--   why 0135 ships disarmed. Note also that the address erasure below is
--   immediate and is NOT recoverable even in principle: a restore path would give
--   the account back and could not give the Organisation contact addresses back.
--
--   ADR-0057 — AND IT ERASES ORGANISATION-HELD ADDRESSES NOW, NOT AT THE END OF
--   THE WINDOW. When ADR-0057 was written the 30-day hard delete HAD NEVER BEEN
--   BUILT. The cascade is correct — organisation_membership.account_id ->
--   public.account (0104) -> auth.users (0012), both ON DELETE CASCADE — and
--   nothing ever triggered it: staging runs five pg_cron jobs (verified 2026-08-08)
--   and none purges accounts, and no function or job anywhere in the repo deleted
--   an account row — the only textual hit was a commented-out line in a staging
--   demo script.
--
--   0135 BUILT THE JOB, AND THIS ERASURE STAYS WHERE IT IS. public.purge_closed_
--   accounts now exists, but it ships DISARMED (it reports and deletes nothing)
--   and NOTHING SCHEDULES IT — no pg_cron entry is created, deliberately. So the
--   premise of ADR-0057's decision is unchanged in practice: anything left on a
--   soft-closed row is still left there indefinitely. Erasing the address here,
--   in the same transaction that stamps closed_at, remains correct and is not
--   made redundant by the purge existing. It is also the one thing a future
--   restore path could not undo.
--
--   And organisation_membership.contact_email is the first column this schema holds AS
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
    'data-model.md §7.2 — soft-deletes the caller''s account (30-day window precedes the hard delete; PROTOCOL.md §9.5 "Account close", NOT §8.5, which every earlier version of this comment cited and which is about the capture-time on-disk residual). The hard delete is public.purge_closed_accounts (0135), which ships DISARMED and is not scheduled. NOTHING CLEARS closed_at: a close is one-way and the window has no recovery path. ADR-0057: this function ALSO erases, immediately, every address an Organisation holds for this account, because nothing was ever going to come along later and do it — a decision the purge existing does not reverse, and the one part of a close that a restore path could not undo. The membership rows survive: belonging is the Organisation''s record, the address is the account holder''s. IT IS THE ONLY ERASER IN THE TRANSACTIONAL ENVIRONMENT AND REACHES NO FURTHER: since A41 (0133) there is one audit log, and a removed member''s recorded address written onto an organisation.member_removed row (A29 / ADR-0059) is retained under the audit carve-out — erasure clears the transactional environment, the audit environment is kept for child-safety traceability and never used to contact anybody (ADR-0057 §8). A retention period for those rows is owed and not set (A42).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.close_account()                              from public, anon;
grant execute on function public.close_account()                               to authenticated;
