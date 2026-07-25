-- public.transfer_licence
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
-- transfer_licence(licence_id, new_assignee)
--   Re-assigns a seat (§7.8). Owner-gated. Re-points assignee_id. The new
--   assignee must exist. Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.transfer_licence(
    p_licence_id   uuid,
    p_new_assignee uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'transfer_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_new_assignee and a.closed_at is null) then
        raise exception 'transfer_licence: new assignee account % does not exist', p_new_assignee;
    end if;
    update public.licence set assignee_id = p_new_assignee where id = p_licence_id;
end;
$$;

comment on function public.transfer_licence(uuid, uuid) is
    'data-model.md §7.8 — re-assigns a licence seat to a new account (is_licence_owner-gated).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.transfer_licence(uuid, uuid)   from public, anon;
grant execute on function public.transfer_licence(uuid, uuid)    to authenticated;
