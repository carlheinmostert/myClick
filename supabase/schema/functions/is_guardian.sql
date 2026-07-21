-- public.is_guardian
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
-- is_guardian(person_id) — is the caller a guardian (primary OR co) of the
-- person? (§8.2) Gates enrol, re-enrol, store embedding, opt-in, handover.
-- ---------------------------------------------------------------------------
create or replace function public.is_guardian(p_person_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.guardianship g
        where g.person_id = p_person_id
          and g.account_id = auth.uid()
    );
$$;

comment on function public.is_guardian(uuid) is
    'data-model.md §8.2 — true when the caller is a primary or co guardian of the person.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.is_guardian(uuid)         from public, anon;
grant execute on function public.is_guardian(uuid)          to authenticated;
