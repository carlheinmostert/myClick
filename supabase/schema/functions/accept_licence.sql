-- public.accept_licence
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
-- accept_licence(licence_id)  [2]
--   Accepts an assigned seat (§7.8; bundled with accept_capture). Assignee-
--   gated: the caller must be the licence's assignee. v1 acceptance is the
--   assignee confirming the assignment; the assignment is already recorded, so
--   acceptance is a validated, idempotent acknowledgement. (No separate
--   "accepted" column in 2a; assignment + assignee-confirmation is the contract.)
-- ---------------------------------------------------------------------------
create or replace function public.accept_licence(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_assignee(p_licence_id) then
        raise exception 'accept_licence: caller is not the assignee of %', p_licence_id;
    end if;
    -- Assignee confirms. Idempotent no-op beyond the validated gate in v1.
    return;
end;
$$;

comment on function public.accept_licence(uuid) is
    'data-model.md §7.8 [2] — assignee accepts an assigned seat (is_assignee-gated; idempotent).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.accept_licence(uuid)           from public, anon;
grant execute on function public.accept_licence(uuid)            to authenticated;
