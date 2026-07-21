-- public.is_assignee
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0005_predicates.sql.
-- True-latest definition taken from 0005_predicates.sql.

-- ---------------------------------------------------------------------------
-- is_assignee(licence_id) — is the caller the seat's assignee? (§8.2)
-- Assignee gates accept.
-- ---------------------------------------------------------------------------
create or replace function public.is_assignee(p_licence_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.licence l
        where l.id = p_licence_id
          and l.assignee_id = auth.uid()
    );
$$;

comment on function public.is_assignee(uuid) is
    'data-model.md §8.2 — true when the caller is the licence''s assignee.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.is_assignee(uuid)         from public, anon;
grant execute on function public.is_assignee(uuid)          to authenticated;
