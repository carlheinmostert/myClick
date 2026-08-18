-- public.list_organisation_audit_log
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_audit_log(organisation_id)
--
-- Seat-Admin read of the Organisation's audit. Newest first. Non-admins get an empty
-- result rather than an error, matching list_organisation_member_rows.
--
-- ---------------------------------------------------------------------------
-- A41: IT READS THE ONE AUDIT LOG, AND THE AUDIENCE IS THE GATE
-- ---------------------------------------------------------------------------
-- organisation_audit_log was merged into audit_log and dropped (0133). The shape of the
-- result is unchanged, deliberately — the console's Audit log room, its action labels and
-- its detail renderer all keep working untouched.
--
-- `audience = 'organisation'` is doing real work and is not decoration. audit_log now
-- holds, for the same Organisation and often under the SAME ACTION STRING, rows that a
-- Seat-Admin must not be shown: the operator-side halves of every pre-A41 dual write,
-- where one event was recorded twice because there were two tables. Filtering on
-- organisation_id alone would return both and the room would show every historical event
-- twice.
--
-- ---------------------------------------------------------------------------
-- THE SHIP-FORWARD HOLE IS CLOSED
-- ---------------------------------------------------------------------------
-- This header used to end "Ship-forward only — there is no backfill", and that sentence
-- described a real gap: every organisation event before A24 went to audit_log with
-- click_id NULL, where no client RPC could reach it, so no school could see its own first
-- weeks. 0133 promoted exactly those rows — the ones with no partner in the retired table,
-- so nothing is shown twice — on Carl's decision that "a school finding a hole in its own
-- audit trail is worse than a school seeing old rows". On staging that is 21 rows a
-- Seat-Admin gains.
--
-- STABLE, security definer, empty search_path. Granted to authenticated.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_audit_log(p_organisation_id uuid)
returns table (
    id              uuid,
    created_at      timestamptz,
    actor_id        uuid,
    action          text,
    detail          jsonb,
    invoice_number  text
)
language sql
stable
security definer
set search_path = ''
as $$
    select a.id, a.created_at, a.actor_id, a.action, a.detail, a.invoice_number
      from public.audit_log a
     where a.organisation_id = p_organisation_id
       and a.audience        = 'organisation'
       and public.is_organisation_admin(p_organisation_id)
     order by a.created_at desc, a.id desc;
$$;

comment on function public.list_organisation_audit_log(uuid) is
    'A24 / A41 — Seat-Admin list of an Organisation''s audit rows (newest first). Non-admins get an empty result, not an error. Append-only; no client write path. Reads public.audit_log, the ONLY audit log since 0133 merged organisation_audit_log into it. The audience = ''organisation'' filter is load-bearing rather than decorative: audit_log also holds the operator-side halves of every pre-A41 dual write, under the same action string and for the same Organisation, and filtering on organisation_id alone would show every historical event twice. No longer ship-forward-only — 0133 promoted the pre-A24 organisation rows that no client could ever reach, so a school can see its own first weeks.';

revoke execute on function public.list_organisation_audit_log(uuid) from public, anon;
grant  execute on function public.list_organisation_audit_log(uuid)  to authenticated;
