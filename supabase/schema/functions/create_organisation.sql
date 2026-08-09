-- public.create_organisation
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE (ADR-0050). Do NOT add a migration to change it.

-- ---------------------------------------------------------------------------
-- create_organisation(name, billing_email) -> organisation id
-- Self-scoped: the caller becomes the organisation's first ACTIVE admin, by
-- construction. Not gated on the salesperson flag — a salesperson opening an
-- organisation and an operator doing it are the same act.
--
-- IT ALSO RECORDS THE FOUNDER'S OWN ADDRESS (ADR-0057), because this is where the
-- founder's membership row is minted and no other writer will ever fill it: the
-- 0112 backfill is one-shot, and accept_organisation_invitation never runs for
-- somebody who created the Organisation. Without this every Organisation founded
-- after 0112 has a founding admin who is a permanent UUID on their co-admins'
-- screens, masked on their own screen by the console's "You" branch.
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
    v_contact text;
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

    -- ADR-0057 — resolved once. NULL for an unconfirmed address or a closed
    -- account, and then all three columns stay null together
    -- (organisation_membership_contact_email_triple).
    v_contact := public._organisation_contact_email(v_account);

    insert into public.organisation (name, billing_email, created_by)
    values (btrim(p_name), btrim(p_billing_email), v_account)
    returning id into v_org;

    insert into public.organisation_membership
        (organisation_id, account_id, role, state, joined_at,
         contact_email, contact_email_provenance, contact_email_recorded_at)
    values
        (v_org, v_account, 'admin', 'active', now(),
         v_contact,
         case when v_contact is null then null
              else 'snapshot'::public.organisation_contact_provenance end,
         case when v_contact is null then null else now() end);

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
