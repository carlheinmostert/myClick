-- public.list_organisation_members
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_members(organisation_id)
-- Admin-gated INSIDE the query: a non-admin gets an empty result rather than an
-- error, matching list_pending_capture_requests.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_members(p_organisation_id uuid)
returns table (
    account_id uuid,
    role       public.organisation_role,
    state      public.organisation_member_state,
    joined_at  timestamptz,
    removed_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id, m.role, m.state, m.joined_at, m.removed_at
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by m.joined_at;
$$;

comment on function public.list_organisation_members(uuid) is
    'ADR-0055 — the admin roster read. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_members(uuid) from public, anon;
grant execute on function public.list_organisation_members(uuid)  to authenticated;
