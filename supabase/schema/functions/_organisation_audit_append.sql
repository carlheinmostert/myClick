-- public._organisation_audit_append
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_audit_append(organisation_id, action, detail, invoice_number)
--
-- THE ONLY WRITER of organisation_audit_log. SECURITY DEFINER, search_path-
-- pinned, no client grant. Fail-loud: if the insert cannot land, the caller
-- raises and the surrounding monetary-impact write rolls back with it. There is
-- no silent skip path.
--
-- detail must not carry invitee emails. Counts, invitation ids, account ids and
-- products are fine; addresses belong on membership rows that ADR-0057 can erase.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_audit_append(
    p_organisation_id uuid,
    p_action          text,
    p_detail          jsonb default '{}'::jsonb,
    p_invoice_number  text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if p_organisation_id is null then
        raise exception '_organisation_audit_append: organisation_id must be non-null';
    end if;
    if p_action is null or btrim(p_action) = '' then
        raise exception '_organisation_audit_append: action must be non-null';
    end if;

    insert into public.organisation_audit_log
        (organisation_id, actor_id, action, detail, invoice_number)
    values
        (p_organisation_id,
         auth.uid(),
         p_action,
         coalesce(p_detail, '{}'::jsonb),
         p_invoice_number);

    if not found then
        raise exception '_organisation_audit_append: insert into organisation_audit_log wrote no row for action %', p_action;
    end if;
end;
$$;

comment on function public._organisation_audit_append(uuid, text, jsonb, text) is
    'A24 — internal Organisation audit append (the only writer of organisation_audit_log). Fail-loud; no client grant. detail must not store invitee emails.';

revoke execute on function public._organisation_audit_append(uuid, text, jsonb, text)
    from public, anon, authenticated;
