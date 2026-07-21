-- public.is_self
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
-- is_self(account_id) — is the argument the caller's own account? (§8.2)
-- Gates account create / close / export.
-- ---------------------------------------------------------------------------
create or replace function public.is_self(p_account_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select p_account_id is not null and p_account_id = auth.uid();
$$;

comment on function public.is_self(uuid) is
    'data-model.md §8.2 — true when the argument is the caller''s own account.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.is_self(uuid)             from public, anon;
grant execute on function public.is_self(uuid)              to authenticated;
