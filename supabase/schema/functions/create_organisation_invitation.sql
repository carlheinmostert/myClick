-- public.create_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- create_organisation_invitation(organisation_id, role, expiry, max_uses)
--   -> the token, as text
--
-- The PROPOSE half of the two-sided grant. Admin-gated: unlike the Click's
-- create_invite, which was widened to is_member by 0061, admission to a
-- commercial entity is not a peer act — and the same gate applies to the revoke
-- half, so nobody can mint an invitation they cannot subsequently kill.
--
-- NOT idempotent, by design and matching create_invite: every call mints a new
-- row and returns a new token. There is no "reuse the live invitation" path,
-- because two admins sharing a cohort link must be able to revoke independently.
--
-- max_uses defaults to 1 (single-use, the staff case). Pass NULL for a reusable
-- cohort link (the four-hundred-parents case).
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
declare
    v_token uuid;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'create_organisation_invitation: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;
    if p_expiry is null then
        raise exception 'create_organisation_invitation: expiry must be non-null';
    end if;
    if p_max_uses is not null and p_max_uses < 1 then
        raise exception 'create_organisation_invitation: max_uses must be null (unlimited) or >= 1';
    end if;

    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses)
    values
        (p_organisation_id, auth.uid(), coalesce(p_role, 'member'), p_expiry, p_max_uses)
    returning id into v_token;

    -- The token itself is NEVER audited: the audit log is readable by more eyes
    -- than the invitation is, and a logged bearer token is a live credential.
    perform public._audit_append(
        null, 'organisation.invitation_created', 'organisation', p_organisation_id,
        jsonb_build_object('role', coalesce(p_role, 'member'), 'max_uses', p_max_uses)
    );

    return v_token::text;
end;
$$;

comment on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer) is
    'ADR-0055 — mints a durable, revocable organisation invitation and returns the row id as the shareable token. Admin-gated on both mint and revoke. max_uses defaults to 1; NULL means a reusable cohort link. Names no invitee: binding happens at accept time.';

revoke execute on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer) from public, anon;
grant execute on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer)  to authenticated;
