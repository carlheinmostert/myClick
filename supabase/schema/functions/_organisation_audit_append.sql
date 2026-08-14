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
-- detail must not carry INVITEE emails: an invitation batch records counts, not who
-- was in it. Counts, invitation ids, account ids and products are fine.
--
-- A29 (2026-08-14) NAMED ONE EXCEPTION, AND IT IS A REVERSAL. This header used to
-- say addresses belong on membership rows and nowhere else, because ADR-0057 could
-- erase a membership row. Removal now DELETES that row (ADR-0059), which means the
-- console can no longer resolve WHO an audit row was about by joining to the live
-- members table — it renders a bare UUID. Carl: "We definitely need the name. Nobody
-- will accept an audit trail where things are just going up and down, but not for
-- which person."
--
-- SO: THE SUBJECT'S RECORDED ADDRESS MAY BE STORED, ON A MONETARY-IMPACT ROW THAT
-- HAS A SUBJECT, CAPTURED AT WRITE TIME AND NEVER UPDATED. Today exactly one writer
-- does it — remove_organisation_member, the one act that destroys the record the
-- console used to read. The set is deliberately small: the narrower it is, the more
-- defensible the retention, and widening it to every action would make this log a
-- second address book. public.audit_log is NOT in scope and must never be: it is not
-- erasable through any RPC, so an address written there outlives every erasure
-- ADR-0057 promises.
--
-- A RETENTION PERIOD FOR THESE ROWS IS OWED AND NOT SET. ADR-0059 §5 records that
-- as an open obligation rather than inventing a number.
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
    'A24 — internal Organisation audit append (the only writer of organisation_audit_log). Fail-loud; no client grant. detail must not store invitee emails. A29 names ONE exception: a monetary-impact row that has a SUBJECT may carry that subject''s recorded address, captured at write time and never updated, because the row it used to be resolved from can now be deleted (ADR-0059). Today only remove_organisation_member does. public.audit_log is never in scope for it.';

revoke execute on function public._organisation_audit_append(uuid, text, jsonb, text)
    from public, anon, authenticated;
