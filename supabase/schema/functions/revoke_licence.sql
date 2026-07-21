-- public.revoke_licence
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
-- revoke_licence(licence_id)
--   Revokes a seat (§7.8). Owner-gated. Unassigns (assignee_id := null). The
--   seat remains owned and re-assignable. Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.revoke_licence(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'revoke_licence: caller does not own licence %', p_licence_id;
    end if;
    update public.licence set assignee_id = null where id = p_licence_id;
end;
$$;

comment on function public.revoke_licence(uuid) is
    'data-model.md §7.8 — revokes (unassigns) a licence seat (is_licence_owner-gated; idempotent).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.revoke_licence(uuid)           from public, anon;
grant execute on function public.revoke_licence(uuid)            to authenticated;
