-- public.bulk_reject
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
-- bulk_reject(optin_ids[], reason)
--   Rejects many opt-ins (§7.9). Admin-gated per opt-in's Click. Audited.
-- ---------------------------------------------------------------------------
create or replace function public.bulk_reject(
    p_optin_ids uuid[],
    p_reason    text default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_id    uuid;
    v_click uuid;
    v_count integer := 0;
begin
    if p_optin_ids is null then
        return 0;
    end if;

    foreach v_id in array p_optin_ids
    loop
        select click_id into v_click from public.optin where id = v_id;
        if v_click is null then
            raise exception 'bulk_reject: optin % not found', v_id;
        end if;
        if not public.is_admin(v_click) then
            raise exception 'bulk_reject: caller is not an admin of the Click for optin %', v_id;
        end if;

        update public.optin set state = 'rejected'
         where id = v_id and state = 'pending';
        if found then
            v_count := v_count + 1;
            perform public._audit_append(v_click, 'reject_optin', 'optin', v_id,
                                         jsonb_build_object('reason', p_reason));
        end if;
    end loop;

    return v_count;
end;
$$;

comment on function public.bulk_reject(uuid[], text) is
    'data-model.md §7.9 — rejects many opt-ins with a reason (is_admin-gated per Click; audited).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.bulk_reject(uuid[], text)          from public, anon;
grant execute on function public.bulk_reject(uuid[], text)           to authenticated;
