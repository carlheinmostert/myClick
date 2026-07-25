-- public.get_world_id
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
-- 4. get_world_id -- the client's only door to the value
-- ===========================================================================
--
-- Returns this deployment's world id. Authenticated callers only, per the house
-- ACL (0032) -- not because the value is secret (it is public, and §11.18 lists
-- it as relay-visible metadata) but because there is no unauthenticated caller
-- with any legitimate use for it: every consumer is a crypto path that already
-- requires a signed-in principal.
--
-- FAILS LOUD ON AN UNBOOTSTRAPPED DEPLOYMENT. If no world row exists, this
-- raises rather than returning null. A null world would flow into the client's
-- context derivation and produce artifacts that are individually well-formed and
-- permanently unopenable -- corruption that surfaces later and elsewhere. The
-- no-silent-fallbacks rule is load-bearing here in the strongest sense: there is
-- no safe default value for this field, so there is no fallback to write.
--
-- The client calls this once and PINS the result (ADR-0051 §3.2). It is not a
-- per-call lookup: a client that re-read and re-adopted this value on every call
-- would follow a relay that changed its answer, which is the silent world
-- migration the pin exists to prevent.
create or replace function public.get_world_id()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_world_id uuid;
begin
    if auth.uid() is null then
        raise exception 'get_world_id: no authenticated principal';
    end if;

    -- At most one row exists by construction (§1), so this needs no ordering,
    -- no limit and no tie-break. If that ever returns more than one row the
    -- singleton constraints have been dropped, and the resulting "more than one
    -- row returned by a subquery" error is the correct, loud outcome.
    select w.id into v_world_id from public.world w;

    if v_world_id is null then
        raise exception
            'get_world_id: this deployment has no world row. It was not bootstrapped by migration 0091, or the row was removed. Every protocol context binding needs this value, so no cryptographic operation can proceed without it.';
    end if;

    return v_world_id;
end;
$$;

comment on function public.get_world_id() is
    'PROTOCOL.md §2 / §2.1, ADR-0051 -- returns this deployment''s world_id, the outermost field of all seven protocol context bindings and of the Stream envelope AAD. Authenticated callers only. Raises rather than returning null on an unbootstrapped deployment: a null world would derive well-formed, permanently unopenable artifacts. Clients call this ONCE and pin the result; it is not a per-call lookup. Migration 0091.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- 5. EXECUTE grants -- authenticated only; revoke public + anon
-- ===========================================================================
--
-- Both grantees, always, in the same statement -- the house pattern from 0032,
-- and the reason is spelled out at length in 0089's MECHANISM 0: Supabase's
-- stock bootstrap grants EXECUTE to anon explicitly AND PostgreSQL defaults to
-- EXECUTE TO PUBLIC, so severing one leaves the other standing. A revoke naming
-- only one of them is a half-fix that reads as a whole one.
revoke execute on function public.get_world_id()      from public, anon;
grant  execute on function public.get_world_id()      to   authenticated;
