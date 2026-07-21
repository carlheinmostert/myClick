-- 0091_world_singleton.test.sql
--
-- Tests migration 0091 -- public.world, its immutability triggers, and
-- get_world_id(). PROTOCOL.md §2 / §2.1; ADR-0051.
--
-- WHAT IS ACTUALLY WORTH TESTING HERE. The world id is the outermost field of
-- all seven protocol context bindings, so the properties that matter are not
-- "can I read it back" but the three invariants every binding rests on:
--
--   A. there is exactly ONE world, and a second cannot be minted;
--   B. the one that exists cannot CHANGE (an update orphans every key in the
--      deployment, and does so silently -- nothing breaks at the moment it runs);
--   C. an absent world FAILS LOUD rather than resolving to null, because a null
--      world derives well-formed, permanently unopenable artifacts.
--
-- (C) is the one that would be easy to leave untested and is the most important:
-- it is the no-silent-fallbacks rule at the exact point where a silent fallback
-- would be undetectable until much later, somewhere else.
--
-- RUN:
--   psql "$LOCAL_DB_URL" -f supabase/tests/0091_world_singleton.test.sql
--
-- NOTE ON WHEN THIS ACTUALLY RUNS: as recorded in 0089's header, CI does not
-- currently execute supabase/tests/ at all. The workflow that does exists on the
-- unmerged branch chore/ci-run-sql-tests. This file is written to that runner's
-- contract (plain psql, ON_ERROR_STOP, exit code = pass/fail) so it is picked up
-- the moment that branch lands.

begin;

-- ---------------------------------------------------------------------------
-- Rig validity first -- fail loud if the roles the ACL assertions depend on are
-- absent, rather than silently passing a test that checked nothing (the 0089
-- idiom).
-- ---------------------------------------------------------------------------
do $$
declare
    v_missing text;
begin
    select string_agg(r.rolname, ', ')
      into v_missing
      from (values ('anon'), ('authenticated')) as r(rolname)
     where not exists (select 1 from pg_roles p where p.rolname = r.rolname);

    if v_missing is not null then
        raise exception
            'TEST RIG INVALID: role(s) % do not exist; the ACL assertions below would pass vacuously', v_missing;
    end if;
end $$;

do $$
declare
    v_world_id   uuid;
    v_second     uuid;
    v_returned   uuid;
    v_count      integer;
    v_principal  uuid := gen_random_uuid();
    v_version    text;
    v_variant    text;
begin
    -- =======================================================================
    -- A. Exactly one world exists, and it is structurally a UUIDv4
    -- =======================================================================
    select count(*) into v_count from public.world;
    if v_count <> 1 then
        raise exception 'FAIL A1: expected exactly 1 world row, found %', v_count;
    end if;

    select id into v_world_id from public.world;
    if v_world_id is null then
        raise exception 'FAIL A2: the world row exists but its id is null';
    end if;

    -- §11.2.1 requires the RFC version/variant bits and forbids the nil UUID.
    v_version := substring(v_world_id::text, 15, 1);
    v_variant := substring(v_world_id::text, 20, 1);
    if v_version <> '4' then
        raise exception 'FAIL A3: world id % has version nibble % (want 4)', v_world_id, v_version;
    end if;
    if v_variant not in ('8', '9', 'a', 'b') then
        raise exception 'FAIL A4: world id % has variant nibble % (want 8/9/a/b)', v_world_id, v_variant;
    end if;
    if v_world_id = '00000000-0000-0000-0000-000000000000'::uuid then
        raise exception 'FAIL A5: world id is the nil UUID, which §11.2.1 forbids';
    end if;

    -- =======================================================================
    -- B. A second world cannot be minted
    -- =======================================================================
    -- The singleton lock is a CHECK (is_singleton) + UNIQUE (is_singleton) pair,
    -- so the second insert must collide regardless of what id it carries.
    begin
        insert into public.world (is_singleton) values (true);
        raise exception 'FAIL B1: a second world row was accepted; the singleton lock is not holding';
    exception
        when unique_violation then
            null;  -- expected
    end;

    -- ...and an explicit false does not sneak past the UNIQUE by being a
    -- different value, because the CHECK forbids it outright.
    begin
        insert into public.world (is_singleton) values (false);
        raise exception 'FAIL B2: a world row with is_singleton = false was accepted; the CHECK is not holding';
    exception
        when check_violation then
            null;  -- expected
    end;

    select count(*) into v_count from public.world;
    if v_count <> 1 then
        raise exception 'FAIL B3: after two rejected inserts there are % world rows (want 1)', v_count;
    end if;

    -- =======================================================================
    -- C. The world cannot change -- update and delete both refuse
    -- =======================================================================
    -- This is the invariant with the widest blast radius and the quietest
    -- failure: an UPDATE succeeds harmlessly at the moment it runs and makes
    -- every key, wrap and publication in the deployment permanently unopenable,
    -- with the symptom surfacing much later and somewhere else.
    begin
        update public.world set id = gen_random_uuid();
        raise exception 'FAIL C1: the world id was UPDATED; the immutability trigger is not holding';
    exception
        when raise_exception then
            if position('immutable' in sqlerrm) = 0 then
                raise;  -- a different failure than the one under test
            end if;
    end;

    begin
        delete from public.world;
        raise exception 'FAIL C2: the world row was DELETED; the immutability trigger is not holding';
    exception
        when raise_exception then
            if position('immutable' in sqlerrm) = 0 then
                raise;
            end if;
    end;

    -- The row survived both, unchanged.
    select id into v_second from public.world;
    if v_second is distinct from v_world_id then
        raise exception 'FAIL C3: world id changed from % to %', v_world_id, v_second;
    end if;

    -- =======================================================================
    -- D. get_world_id returns the world to an authenticated caller
    -- =======================================================================
    perform set_config('request.jwt.claim.sub', v_principal::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_principal::text)::text, true);

    v_returned := public.get_world_id();
    if v_returned is distinct from v_world_id then
        raise exception 'FAIL D1: get_world_id returned % (want %)', v_returned, v_world_id;
    end if;

    -- It is stable across calls -- the client pins one value, so a read that
    -- varied would be a live defect rather than a cosmetic one.
    if public.get_world_id() is distinct from v_world_id then
        raise exception 'FAIL D2: get_world_id is not stable across calls';
    end if;

    -- =======================================================================
    -- E. get_world_id refuses an unauthenticated caller
    -- =======================================================================
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claims', '', true);

    begin
        v_returned := public.get_world_id();
        raise exception 'FAIL E1: get_world_id returned % with no authenticated principal', v_returned;
    exception
        when raise_exception then
            if position('no authenticated principal' in sqlerrm) = 0 then
                raise;
            end if;
    end;

    raise notice 'PASS 0091: world singleton, immutability and get_world_id assertions passed (world_id = %)', v_world_id;
end $$;

-- ---------------------------------------------------------------------------
-- F. The unbootstrapped deployment fails LOUD, not null
-- ---------------------------------------------------------------------------
-- Run in its own block because it must remove the world row to create the
-- condition, and it can only do that by dropping the guard trigger first. The
-- surrounding transaction is rolled back, so nothing here escapes -- but the
-- ordering matters: the trigger is restored before the block ends so a partial
-- failure cannot leave a rig with no guard.
--
-- This is the no-silent-fallbacks rule at its sharpest. A get_world_id that
-- returned null on an unbootstrapped deployment would hand null into the
-- client's context derivation, and every artifact minted from it would be
-- individually well-formed and permanently unopenable.
do $$
declare
    v_principal uuid := gen_random_uuid();
    v_returned  uuid;
begin
    perform set_config('request.jwt.claim.sub', v_principal::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_principal::text)::text, true);

    drop trigger world_no_delete on public.world;
    delete from public.world;

    begin
        v_returned := public.get_world_id();
        raise exception 'FAIL F1: get_world_id returned % on a deployment with no world row (want a raise)', v_returned;
    exception
        when raise_exception then
            if position('no world row' in sqlerrm) = 0 then
                raise;
            end if;
    end;

    create or replace trigger world_no_delete
        before delete on public.world
        for each row execute function public.world_is_immutable();

    raise notice 'PASS 0091: an unbootstrapped deployment fails loud rather than resolving to null';
end $$;

-- ---------------------------------------------------------------------------
-- G. ACL -- neither public nor anon may execute either function
-- ---------------------------------------------------------------------------
-- Both grantees checked SEPARATELY and on purpose: per 0089's MECHANISM 0 there
-- are two independent routes by which anon can reach a function (PostgreSQL's
-- EXECUTE TO PUBLIC default and Supabase's explicit grant to anon), and severing
-- one leaves the other standing. A test that checked only one would pass on a
-- half-fixed function.
do $$
declare
    v_offenders text;
begin
    select string_agg(format('%s (%s)', f.fn, f.grantee), ', ')
      into v_offenders
      from (
        select fn, grantee
          from unnest(array['public.get_world_id()', 'public.world_is_immutable()']) as fn,
               unnest(array['public', 'anon'])                                       as grantee
         where has_function_privilege(grantee, fn, 'EXECUTE')
      ) f;

    if v_offenders is not null then
        raise exception 'FAIL G1: EXECUTE is still reachable: %', v_offenders;
    end if;

    if not has_function_privilege('authenticated', 'public.get_world_id()', 'EXECUTE') then
        raise exception 'FAIL G2: authenticated cannot execute get_world_id; the grant is missing';
    end if;

    -- world_is_immutable is granted to nobody -- nothing should ever call it
    -- directly, and revoking EXECUTE does not stop the trigger firing
    -- (PostgreSQL checks it at CREATE TRIGGER time, not at fire time).
    if has_function_privilege('authenticated', 'public.world_is_immutable()', 'EXECUTE') then
        raise exception 'FAIL G3: authenticated can execute world_is_immutable; it should be granted to nobody';
    end if;

    raise notice 'PASS 0091: ACL assertions passed (public + anon revoked on both, authenticated granted on the read only)';
end $$;

rollback;
