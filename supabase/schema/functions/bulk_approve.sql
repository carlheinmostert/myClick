-- public.bulk_approve
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0011_approvals_audit.sql.
-- True-latest definition taken from 0011_approvals_audit.sql.

-- ---------------------------------------------------------------------------
-- bulk_approve(optin_ids[])
--   Approves many opt-ins (§7.9). Admin-gated PER opt-in's Click (a batch may
--   only contain opt-ins the caller administers; any foreign one aborts the
--   whole batch — fail loud, no partial silent application). Writes an audit
--   entry. Idempotent: already-approved opt-ins are skipped.
-- ---------------------------------------------------------------------------
create or replace function public.bulk_approve(p_optin_ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_id      uuid;
    v_click   uuid;
    v_count   integer := 0;
begin
    if p_optin_ids is null then
        return 0;
    end if;

    foreach v_id in array p_optin_ids
    loop
        select click_id into v_click from public.optin where id = v_id;
        if v_click is null then
            raise exception 'bulk_approve: optin % not found', v_id;
        end if;
        if not public.is_admin(v_click) then
            raise exception 'bulk_approve: caller is not an admin of the Click for optin %', v_id;
        end if;

        update public.optin set state = 'approved'
         where id = v_id and state = 'pending';
        if found then
            v_count := v_count + 1;
            perform public._audit_append(v_click, 'approve_optin', 'optin', v_id, '{}'::jsonb);
        end if;
    end loop;

    return v_count;
end;
$$;

comment on function public.bulk_approve(uuid[]) is
    'data-model.md §7.9 — approves many opt-ins (is_admin-gated per Click; audited; idempotent).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.bulk_approve(uuid[])               from public, anon;
grant execute on function public.bulk_approve(uuid[])                to authenticated;
