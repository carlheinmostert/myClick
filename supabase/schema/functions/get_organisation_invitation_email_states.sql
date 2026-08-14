-- public.get_organisation_invitation_email_states
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- get_organisation_invitation_email_states(organisation, invitation_ids[])
--   -> (invitation_id, email_state) rows in input order (missing ids omitted)
--
-- Admin read used by the console after mint / Re-send so it can fail loud when
-- the invitation row exists but the email never left (email_state never reaches
-- 'sent'). Does not return addresses.
-- ---------------------------------------------------------------------------
create or replace function public.get_organisation_invitation_email_states(
    p_organisation_id uuid,
    p_invitation_ids  uuid[]
)
returns table (
    invitation_id uuid,
    email_state   text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if p_invitation_ids is null or cardinality(p_invitation_ids) = 0 then
        return;
    end if;

    if not public.is_organisation_admin(p_organisation_id) then
        return;
    end if;

    return query
    select i.id, i.email_state
      from public.organisation_invitation i
      join unnest(p_invitation_ids) with ordinality as asked(id, ord)
        on asked.id = i.id
     where i.organisation_id = p_organisation_id
     order by asked.ord;
end;
$$;

comment on function public.get_organisation_invitation_email_states(uuid, uuid[]) is
    'A20 — admin poll of invitation email_state after mint / Re-send, so the console can refuse to claim success when mail never left.';

revoke execute on function public.get_organisation_invitation_email_states(uuid, uuid[]) from public, anon;
grant  execute on function public.get_organisation_invitation_email_states(uuid, uuid[]) to authenticated;
