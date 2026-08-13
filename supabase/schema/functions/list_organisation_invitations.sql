-- public.list_organisation_invitations
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_invitations(organisation_id)
--
-- THE COHORT LINKS, AND ONLY THE COHORT LINKS (register decision 3). Since
-- addressed invitations shipped this function narrows to `addressee_email is null`,
-- so the ONE surface that still renders a live BEARER CREDENTIAL is the one still
-- labelled as such. Addressed invitations are people, and they come back on
-- list_organisation_member_rows beside the members they will become; a cohort link
-- is a key, and it belongs on a screen that says so.
--
-- The narrowing is a body change only. The return type and the grants are
-- untouched, so this is a plain CREATE OR REPLACE with no drop and no ACL to lose —
-- which is exactly the hazard 0112's header spends a page on.
--
-- Returns invitation_id, which IS the token. That is deliberate: an admin who
-- minted a link needs to re-share or revoke it, and the gate below already
-- restricts this to admins of that organisation. For an ADDRESSED invitation the id
-- is not a credential at all, and it is returned by the members read instead.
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
       and i.addressee_email is null
       and public.is_organisation_admin(p_organisation_id)
     order by i.created_at desc;
$$;

comment on function public.list_organisation_invitations(uuid) is
    'ADR-0055 / register decision 3 — the admin view of the Organisation''s COHORT LINKS: unaddressed invitations, where possession of the id IS the authorisation, kept for the forwarding case. Returns the token itself so an admin can re-share or revoke it. ADDRESSED invitations are deliberately excluded and come back on list_organisation_member_rows instead, so the only screen rendering a live bearer credential is the one labelled as one. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_invitations(uuid) from public, anon;
grant execute on function public.list_organisation_invitations(uuid)  to authenticated;
