-- public.click_purpose_immutable
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0078_click_purpose_set.sql, 0089_revoke_public_anon_execute.sql.
-- True-latest definition taken from 0078_click_purpose_set.sql.

-- ===========================================================================
-- 3. Immutability trigger — direct UPDATE/DELETE fail loud; parent CASCADE passes
-- ===========================================================================
create or replace function public.click_purpose_immutable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    -- An UPDATE of a purpose row is never legitimate — the set is write-once.
    if tg_op = 'UPDATE' then
        raise exception 'click purpose set is immutable (no update; create a new Click to use different purposes)';
    end if;

    -- tg_op = 'DELETE'. Allow ONLY a delete cascaded from the parent Click (the row trigger fires
    -- nested inside the FK RI trigger, pg_trigger_depth() >= 2). Block a DIRECT / standalone delete
    -- (depth = 1) fail-loud: purposes die WITH their Click, never on their own. (Verified on PG16:
    -- direct delete -> depth 1; parent-cascade delete -> depth 2.)
    if pg_catalog.pg_trigger_depth() <= 1 then
        raise exception 'click purpose set is immutable (no delete; a purpose is removed only by deleting its Click)';
    end if;

    return old;
end;
$$;

comment on function public.click_purpose_immutable() is
    'data-model.md — enforces click_purpose immutability (consent-purposes-spec §5.3): any DIRECT update or delete RAISES (fail loud); a delete CASCADED from deleting the parent Click (pg_trigger_depth >= 2) is allowed so purposes die with their Click.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- click_purpose_immutable() is a TRIGGER function (prorettype = trigger).
-- PostgREST does not expose trigger functions, and a direct call raises
-- "trigger functions can only be called as triggers" before the body runs, so
-- this grant is not a live vector. It is revoked anyway for two reasons: it
-- keeps the schema clean against the blanket assertion in
-- 0089_no_public_anon_execute.test.sql, and it costs nothing.
--
-- Verified on a throwaway PostgreSQL 15 instance that this does NOT break the
-- trigger: PostgreSQL checks EXECUTE on a trigger function at CREATE TRIGGER
-- time, not at fire time, so an unprivileged role's INSERT still fires the
-- trigger after EXECUTE is revoked from PUBLIC. No grant to authenticated --
-- nothing should ever call this directly.
revoke execute on function public.click_purpose_immutable() from public, anon;
