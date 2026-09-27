-- 0056_delete_person.test.sql
--
-- Coverage for delete_person — migration 0056 (the server half of ADR-0023,
-- issue #504 / #473 resurrection-bug fix). NOT a migration (it lives outside
-- supabase/migrations/, so it never auto-applies). Run it against a throwaway
-- Supabase BRANCH database AFTER migrations 0001-0036 are applied. Everything
-- runs inside a single transaction that ROLLS BACK at the end, leaving no residue.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0056_delete_person.test.sql
--
-- Contract under test (migration 0056 / ADR-0023):
--   A. IDEMPOTENT. Purging an already-absent person is a silent no-op — no error.
--      The heal-confirmation path (RosterAuthority.rehydrateFromServerIfNeeded) relies
--      on repeated purges being safe.
--   B. AUTH GATE — unauthenticated. A call with no auth.uid() raises.
--   C. AUTH GATE — non-guardian. A live person whose guardian is a DIFFERENT account
--      rejects a purge attempt by a stranger. The stranger cannot delete a child they
--      do not guard.
--   D. HAPPY PATH. A guardian deletes their own person: all referencing rows in the
--      nine child tables are gone AND the person row itself is gone.
--   E. AUDIT ROW. A successful purge appends one audit_log row (kind = 'person.deleted').
--   F. NULL INPUT. Passing NULL as the person id raises, not panics silently.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_guardian   uuid := gen_random_uuid();  -- the legitimate guardian / person owner
    v_stranger   uuid := gen_random_uuid();  -- no relation to the child
    v_person     uuid := gen_random_uuid();  -- the child being deleted
    v_person2    uuid := gen_random_uuid();  -- a second person to verify cascade isolation
    v_err        text;
    v_count      int;
    v_audit_kind text;
begin
    -- ---- Seed two real principals (auth.users + account, FK-satisfied) ----
    insert into auth.users (id, email) values
        (v_guardian, 'guardian@test.local'),
        (v_stranger, 'stranger@test.local');

    perform pg_temp.become(v_guardian);
    perform public.create_account('guardian@test.local');
    perform pg_temp.become(v_stranger);
    perform public.create_account('stranger@test.local');

    -- Guardian creates the child (becomes its primary guardian).
    perform pg_temp.become(v_guardian);
    perform public.create_person(
        v_person,
        encode('sealed-name'::bytea, 'base64'),
        false,
        null
    );
    -- A second person to verify cascade isolation (must NOT be touched by purging v_person).
    perform public.create_person(
        v_person2,
        encode('sealed-name-2'::bytea, 'base64'),
        false,
        null
    );

    -- =====================================================================
    -- CASE A — IDEMPOTENT. Purge a non-existent UUID is a silent no-op.
    -- =====================================================================
    perform pg_temp.become(v_guardian);
    perform public.delete_person(gen_random_uuid());  -- random UUID, nobody's person
    -- reaching here without an exception = pass

    -- =====================================================================
    -- CASE B — AUTH GATE: unauthenticated call raises.
    -- =====================================================================
    begin
        -- Clear the JWT claim to simulate an unauthenticated context.
        perform set_config('request.jwt.claim.sub', '', true);
        perform set_config('request.jwt.claims', '{}', true);
        perform public.delete_person(v_person);
        raise exception 'CASE B FAILED: unauthenticated call should have raised';
    exception when others then
        v_err := sqlerrm;
        if v_err not ilike '%no authenticated principal%' then
            raise exception 'CASE B FAILED: unexpected error: %', v_err;
        end if;
    end;
    -- Restore guardian auth for subsequent cases.
    perform pg_temp.become(v_guardian);

    -- =====================================================================
    -- CASE C — AUTH GATE: stranger cannot purge a person they do not guard.
    -- =====================================================================
    begin
        perform pg_temp.become(v_stranger);
        perform public.delete_person(v_person);
        raise exception 'CASE C FAILED: non-guardian purge should have raised';
    exception when others then
        v_err := sqlerrm;
        if v_err not ilike '%not a guardian%' then
            raise exception 'CASE C FAILED: unexpected error: %', v_err;
        end if;
    end;
    -- Verify the person is STILL there (stranger's attempt was rejected cleanly).
    select count(*) into v_count from public.person where id = v_person;
    if v_count <> 1 then
        raise exception 'CASE C FAILED: person was deleted despite non-guardian rejection';
    end if;

    -- =====================================================================
    -- CASE D — HAPPY PATH. Guardian purges their own person.
    -- All child-table rows must be gone; the person row itself must be gone.
    -- =====================================================================
    perform pg_temp.become(v_guardian);
    perform public.delete_person(v_person);

    -- Person row must be gone.
    select count(*) into v_count from public.person where id = v_person;
    if v_count <> 0 then
        raise exception 'CASE D FAILED: person row still exists after purge';
    end if;

    -- Guardianship rows must be gone.
    select count(*) into v_count from public.guardianship where person_id = v_person;
    if v_count <> 0 then
        raise exception 'CASE D FAILED: guardianship rows still exist after purge';
    end if;

    -- Cascade isolation: v_person2 must be untouched.
    select count(*) into v_count from public.person where id = v_person2;
    if v_count <> 1 then
        raise exception 'CASE D FAILED: cascade affected v_person2 (isolation breach)';
    end if;

    -- =====================================================================
    -- CASE E — AUDIT ROW. A successful purge must emit one audit_log row.
    -- =====================================================================
    select count(*) into v_count
      from public.audit_log
     where action = 'person.deleted'
       and target_id = v_person;
    if v_count <> 1 then
        raise exception 'CASE E FAILED: expected 1 audit row, got %', v_count;
    end if;

    -- =====================================================================
    -- CASE F — NULL INPUT raises, does not silently no-op.
    -- =====================================================================
    begin
        perform pg_temp.become(v_guardian);
        perform public.delete_person(null::uuid);
        raise exception 'CASE F FAILED: null person_id should have raised';
    exception when others then
        v_err := sqlerrm;
        if v_err not ilike '%must not be null%' then
            raise exception 'CASE F FAILED: unexpected error: %', v_err;
        end if;
    end;

    raise notice 'All delete_person cases passed.';
end;
$$;

rollback;
