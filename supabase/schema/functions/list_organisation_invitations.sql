-- public.list_organisation_invitations
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_invitations — RETIRED (A22, 2026-08-13).
--
-- The cohort-link list surface is gone with the mint. Addressed invitations are
-- people and come back on list_organisation_member_rows. The signature is kept
-- so a stale client gets this sentence rather than an empty list that looks like
-- "you have no links".
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_invitations(p_organisation_id uuid)
returns table (
    invitation_id uuid,
    offered_role  public.organisation_role,
    expiry        timestamptz,
    max_uses      integer,
    used_count    integer,
    revoked_at    timestamptz,
    created_at    timestamptz,
    created_by    uuid
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
    raise exception 'list_organisation_invitations: we do not want this function — Organisation cohort join links are retired; addressed invitations are on list_organisation_member_rows'
        using errcode = 'feature_not_supported';
end;
$$;

comment on function public.list_organisation_invitations(uuid) is
    'A22 (2026-08-13) — RETIRED. Organisation cohort join links are gone. Always raises. Addressed invitations are returned by list_organisation_member_rows.';

revoke execute on function public.list_organisation_invitations(uuid) from public, anon;
grant execute on function public.list_organisation_invitations(uuid)  to authenticated;
