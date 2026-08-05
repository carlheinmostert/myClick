-- public.create_organisation
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE (ADR-0050). Do NOT add a migration to change it.

-- ---------------------------------------------------------------------------
-- create_organisation(name, billing_email) -> organisation id
-- Self-scoped: the caller becomes the organisation's first ACTIVE admin, by
-- construction. Not gated on the salesperson flag — a salesperson opening an
-- organisation and an operator doing it are the same act.
-- ---------------------------------------------------------------------------
create or replace function public.create_organisation(
    p_name          text,
    p_billing_email text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account uuid := auth.uid();
    v_org     uuid;
begin
    if v_account is null then
        raise exception 'create_organisation: no authenticated principal';
    end if;
    if p_name is null or btrim(p_name) = '' then
        raise exception 'create_organisation: name must be non-empty';
    end if;
    if p_billing_email is null or btrim(p_billing_email) = '' then
        raise exception 'create_organisation: billing_email must be non-empty';
    end if;

    insert into public.organisation (name, billing_email, created_by)
    values (btrim(p_name), btrim(p_billing_email), v_account)
    returning id into v_org;

    insert into public.organisation_membership
        (organisation_id, account_id, role, state, joined_at)
    values
        (v_org, v_account, 'admin', 'active', now());

    perform public._audit_append(
        null, 'organisation.created', 'organisation', v_org,
        jsonb_build_object('name', btrim(p_name))
    );

    return v_org;
end;
$$;

comment on function public.create_organisation(text, text) is
    'ADR-0055 — mints an organisation and the caller''s active admin membership. Self-scoped.';

revoke execute on function public.create_organisation(text, text) from public, anon;
grant execute on function public.create_organisation(text, text)  to authenticated;
