-- public.world_is_immutable
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0091_world_singleton.sql.
-- True-latest definition taken from 0091_world_singleton.sql.

-- ===========================================================================
-- 2. Immutability -- enforced, not merely intended
-- ===========================================================================
--
-- The world id is immutable for the deployment's whole life. Deny-all RLS
-- already stops the application from touching this table, but RLS does not
-- constrain the table owner, a later migration, or anything running as postgres
-- -- which is exactly the population most likely to "fix" this row by hand.
--
-- The consequence of a change is total and silent: every wrapping key in the
-- deployment derives under the old world, so an UPDATE here does not break
-- anything at the moment it runs. It makes every existing key, wrap, ledger
-- envelope and publication permanently unopenable, and the failure surfaces
-- later, elsewhere, as unexplained corruption. That gap between the action and
-- the symptom is the reason this is a trigger rather than a comment.
--
-- Fresh worlds are legitimate -- §11.2.1 permits one -- but only as part of the
-- destructive rebootstrap it specifies, which erases every world-bound row, key,
-- wrap and cache first. That is a deliberate migration that drops this trigger,
-- and it should be, because it should never be reachable by accident.
create or replace function public.world_is_immutable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    raise exception
        'world: the world_id is immutable (PROTOCOL.md §2.1, ADR-0051). Changing or removing it orphans every key, wrap and publication in this deployment. A fresh world is only legitimate as part of the destructive rebootstrap of §11.2.1, which erases all world-bound state first and drops this trigger deliberately.';
end;
$$;

comment on function public.world_is_immutable() is
    'PROTOCOL.md §2.1 / ADR-0051 -- refuses any UPDATE or DELETE on public.world. Guards the invariant against a later migration or a hand edit running as owner, which RLS does not constrain. Migration 0091.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- The trigger function is revoked and granted to nobody. PostgREST does not
-- expose trigger functions and a direct call raises before the body runs, so
-- this is hygiene rather than exposure -- but it keeps the schema clean against
-- the blanket assertion in 0089_no_public_anon_execute.test.sql. Per the note
-- verified there, revoking EXECUTE from PUBLIC does not break the trigger:
-- PostgreSQL checks EXECUTE on a trigger function at CREATE TRIGGER time, not at
-- fire time.
--
-- "Nobody" must name authenticated and service_role too, not just public + anon.
-- Supabase's stock bootstrap runs `alter default privileges in schema public
-- grant execute on functions to anon, authenticated, service_role`, so a freshly
-- created public function carries an EXPLICIT authenticated/service_role EXECUTE
-- grant on top of the PUBLIC default. Revoking only public + anon leaves those
-- two standing, which 0091_world_singleton.test.sql (G3) catches: authenticated
-- can still execute a function this comment says is granted to nobody. Widening
-- the revoke here is the ADR-0050 canonical fix -- grants live in this file and
-- it is re-applied after migrations on every deploy, so it closes the gap in CI
-- and in production without editing applied migration 0091.
revoke execute on function public.world_is_immutable() from public, anon, authenticated, service_role;
