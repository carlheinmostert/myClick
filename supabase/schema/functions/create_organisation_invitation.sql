-- public.create_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- create_organisation_invitation — RETIRED (A22, 2026-08-13).
--
-- Organisation cohort (unaddressed) join links are gone. Minting one is no
-- longer a supported act. Callers must invite by address through
-- invite_organisation_members_by_email. The signature is kept so a stale client
-- gets this sentence rather than "function does not exist".
-- ---------------------------------------------------------------------------
create or replace function public.create_organisation_invitation(
    p_organisation_id uuid,
    p_role            public.organisation_role default 'member',
    p_expiry          timestamptz default (now() + interval '7 days'),
    p_max_uses        integer default 1
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
    raise exception 'create_organisation_invitation: we do not want this function — Organisation cohort join links are retired; invite by address via invite_organisation_members_by_email'
        using errcode = 'feature_not_supported';
end;
$$;

comment on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer) is
    'A22 (2026-08-13) — RETIRED. Organisation cohort join links are gone. Always raises. Use invite_organisation_members_by_email for addressed Member invitations.';

revoke execute on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer) from public, anon;
grant execute on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer)  to authenticated;
