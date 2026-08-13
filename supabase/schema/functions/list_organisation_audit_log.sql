-- public.list_organisation_audit_log
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_audit_log(organisation_id)
--
-- Seat-Admin read of the Organisation monetary-impact audit. Newest first.
-- Non-admins get an empty result rather than an error, matching
-- list_organisation_member_rows. Ship-forward only — there is no backfill.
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
      from public.organisation_audit_log a
     where a.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by a.created_at desc, a.id desc;
$$;

comment on function public.list_organisation_audit_log(uuid) is
    'A24 — Seat-Admin list of Organisation monetary-impact audit rows (newest first). Non-admins get an empty result, not an error. Append-only; no client write path.';

revoke execute on function public.list_organisation_audit_log(uuid) from public, anon;
grant  execute on function public.list_organisation_audit_log(uuid)  to authenticated;
