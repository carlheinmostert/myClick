-- public.assign_licence
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0010_licences_billing.sql.
-- True-latest definition taken from 0010_licences_billing.sql.

-- ---------------------------------------------------------------------------
-- assign_licence(licence_id, assignee_account_id)
--   Assigns a seat (§7.8; usually bundled into propose_capture's offer).
--   Owner-gated. Sets assignee_id. Idempotent. The two-sided accept half is
--   accept_licence. The target account must exist.
-- ---------------------------------------------------------------------------
create or replace function public.assign_licence(
    p_licence_id          uuid,
    p_assignee_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'assign_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_assignee_account_id and a.closed_at is null) then
        raise exception 'assign_licence: assignee account % does not exist', p_assignee_account_id;
    end if;

    update public.licence set assignee_id = p_assignee_account_id where id = p_licence_id;
end;
$$;

comment on function public.assign_licence(uuid, uuid) is
    'data-model.md §7.8 — assigns a licence seat to an account (is_licence_owner-gated).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.assign_licence(uuid, uuid)     from public, anon;
grant execute on function public.assign_licence(uuid, uuid)      to authenticated;
