-- public.list_organisation_invitations
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_invitations(organisation_id)
-- The portal's outstanding-invitations view. This is what replaces the 'invited'
-- membership state a bearer token cannot produce: the answer to "who have we
-- invited and not heard back from" is a list of live invitations, not a list of
-- half-joined people.
--
-- Returns invitation_id, which IS the token. That is deliberate: an admin who
-- minted a link needs to re-share or revoke it, and the gate below already
-- restricts this to admins of that organisation.
--
-- Admin-gated INSIDE the query: a non-admin gets an empty result rather than an
-- error, matching list_pending_capture_requests.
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
language sql
stable
security definer
set search_path = ''
as $$
    select i.id, i.role, i.expiry, i.max_uses, i.used_count,
           i.revoked_at, i.created_at, i.created_by
      from public.organisation_invitation i
     where i.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by i.created_at desc;
$$;

comment on function public.list_organisation_invitations(uuid) is
    'ADR-0055 — the admin view of outstanding organisation invitations, replacing the invited-member list a bearer token cannot produce. Returns the token itself so an admin can re-share or revoke. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_invitations(uuid) from public, anon;
grant execute on function public.list_organisation_invitations(uuid)  to authenticated;
