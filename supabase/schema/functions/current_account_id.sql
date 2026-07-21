-- public.current_account_id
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

-- 0005_predicates.sql
--
-- Implements docs/data-model.md §8.2 — the authorisation predicate vocabulary.
--
-- These are the small, explicit predicate functions that every RPC in families
-- 1-8 (migrations 0006-0011) calls before it acts. They are the in-body
-- authorisation layer described in §8: SECURITY DEFINER functions bypass RLS, so
-- the access-control model places one predicate check inside each RPC.
--
-- Caller identity (§8.4): inside an RPC, auth.uid() resolves to account_id. v1
-- auth is Supabase email magic link only; the account's primary key IS the auth
-- uid (create_account, migration 0006, mints account.id := auth.uid()). So every
-- predicate below resolves the caller as auth.uid() and compares against the
-- relevant ownership/membership row.
--
-- SECURITY NOTES (non-negotiable):
--   * Every function is SECURITY DEFINER (it must read rows the caller's role
--     cannot, because the tables are deny-all RLS) and pins an empty search_path
--     (set search_path = '') with every identifier schema-qualified. This closes
--     the search-path-injection class that the security advisor flags as
--     function_search_path_mutable.
--   * Marked STABLE: they read but never write, and are constant within a
--     statement. This lets the planner fold repeated calls.
--   * EXECUTE is granted to authenticated only; revoked from public and anon.
--     These are internal helpers — clients never call them directly, but a
--     SECURITY DEFINER caller runs as the definer role, so the grant set is
--     about who may invoke, and authenticated is the only legitimate invoker.
--
-- All predicates are NULL-safe: a NULL argument yields false, never an error,
-- because they are used as guards (no exception-driven control flow, §7.1).

-- ---------------------------------------------------------------------------
-- current_account_id() — the caller's account id (auth.uid()).
-- A thin, named indirection so the rest of the layer reads intent, not the raw
-- auth.uid() call, and so a future auth-binding change (2c) has one site.
-- ---------------------------------------------------------------------------
create or replace function public.current_account_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select auth.uid();
$$;

comment on function public.current_account_id() is
    'data-model.md §8.4 — the calling account id; auth.uid() resolves to account_id in v1.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ---------------------------------------------------------------------------
-- EXECUTE grants: authenticated only; revoke public + anon.
-- ---------------------------------------------------------------------------
revoke execute on function public.current_account_id()      from public, anon;
grant execute on function public.current_account_id()       to authenticated;
