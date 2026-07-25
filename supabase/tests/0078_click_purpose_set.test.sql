-- 0078_click_purpose_set.test.sql
--
-- Coverage for the CLICK PURPOSE SET — migration 0078's immutable, server-blind purpose
-- declaration on a Click (#780 / slice 780-1, issue #812). NOT a migration (it lives outside
-- supabase/migrations/, so it never auto-applies). Run against a throwaway Supabase BRANCH
-- database AFTER 0001-0078 are applied (it needs the real auth.users table + auth.uid() claim
-- resolution that 0012 wires). Everything runs inside a single transaction that ROLLS BACK at
-- the end, so it leaves no residue.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0078_click_purpose_set.test.sql
--
-- PROVENANCE / WHAT IS AND IS NOT YET VERIFIED (be precise here — 0055's header claims a real run;
-- this one cannot yet):
--   * VERIFIED empirically on an ephemeral PostgreSQL 16 at authoring time: the pg_trigger_depth()
--     semantics migration 0078's immutability trigger depends on — a DIRECT delete fires the row
--     trigger at depth 1, while a delete cascaded from the parent Click's FK fires it at depth 2.
--     That is the one novel, load-bearing assumption in 0078, and cases B/C/D below encode it.
--   * NOT YET RUN: this file has not been executed against a database (no branch DB is reachable
--     from the build worktree, and nothing may be applied to a live DB). It is OWED a run against a
--     throwaway Supabase branch with 0001-0078 applied, at integration.
-- It seeds principals by DIRECT insert into auth.users + public.account (rather than create_account,
-- whose signature takes an identity pubkey it validates) to keep the test self-contained — the 0055
-- idiom.
--
-- The contract under test (migration 0078; consent-purposes-spec §5.3 / §9 / §10):
--   A. create_click WRITES the declared purpose set, exactly once, in the create transaction.
--   B. A DIRECT UPDATE of a purpose row RAISES (the set is write-once).
--   C. A DIRECT DELETE of a purpose row RAISES (a purpose never dies on its own).
--   D. Deleting the parent CLICK SUCCEEDS and takes its purposes with it — the ON DELETE CASCADE
--      is NOT blocked by the immutability trigger. This is the case that proves the trigger's
--      pg_trigger_depth() logic: direct DML fires it at depth 1 (blocked, cases B/C), a
--      parent-cascade fires it nested at depth >= 2 (allowed, this case).
--   E. get_click_purposes returns the set to an entitled MEMBER and REFUSES a non-member fail-loud.
--   F. A Click created with an EMPTY purpose array has an EMPTY set — the family / pre-#817
--      default (and, per §10, the state every pre-0078 Click keeps forever: create_click is the
--      only writer and no mutate path exists).

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin    uuid := gen_random_uuid();   -- the Click creator (an active admin member)
    v_outsider uuid := gen_random_uuid();   -- an account that is NOT a member of v_click
    v_click    uuid;                        -- created WITH purposes {group_stream, public}
    v_empty    uuid;                        -- created with an EMPTY purpose array
    v_doomed   uuid;                        -- created WITH purposes, then deleted (cascade case)
    v_err      text;
    v_count    integer;
    v_purposes public.click_purpose_kind[];
begin
    -- ---- Seed two real principals (auth.users + account, FK-satisfied) ----
    insert into auth.users (id, email) values
        (v_admin,    'cp_admin@test.local'),
        (v_outsider, 'cp_outsider@test.local');
    insert into public.account (id, auth_ref) values
        (v_admin,    'cp_admin@test.local'),
        (v_outsider, 'cp_outsider@test.local');

    perform pg_temp.become(v_admin);

    -- =====================================================================
    -- CASE A — create_click WRITES the declared purpose set.
    -- 'AAAA' is valid base64 (the name is sealed client-side; the RPC only decodes it).
    -- =====================================================================
    v_click := public.create_click(
        'AAAA', 'school', array['group_stream', 'public']::public.click_purpose_kind[]);

    select array_agg(cp.purpose order by cp.purpose) into v_purposes
      from public.click_purpose cp where cp.click_id = v_click;

    assert v_purposes = array['group_stream', 'public']::public.click_purpose_kind[],
        'CASE A: expected {group_stream, public}, got: ' || coalesce(v_purposes::text, 'NULL');
    raise notice 'CASE A passed: create_click wrote the declared purpose set.';

    -- =====================================================================
    -- CASE B — a DIRECT UPDATE of a purpose row RAISES (write-once).
    -- =====================================================================
    begin
        update public.click_purpose
           set purpose = 'external'
         where click_id = v_click and purpose = 'public';
        raise exception 'CASE B FAILED: a direct update of a purpose row succeeded';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%immutable%',
                'CASE B: expected the immutable error, got: ' || v_err;
    end;

    -- The set is untouched by the rejected update.
    select array_agg(cp.purpose order by cp.purpose) into v_purposes
      from public.click_purpose cp where cp.click_id = v_click;
    assert v_purposes = array['group_stream', 'public']::public.click_purpose_kind[],
        'CASE B: the purpose set must be unchanged after a rejected update, got: '
        || coalesce(v_purposes::text, 'NULL');
    raise notice 'CASE B passed: a direct UPDATE raises; the set is unchanged.';

    -- =====================================================================
    -- CASE C — a DIRECT DELETE of a purpose row RAISES (never dies on its own).
    -- =====================================================================
    begin
        delete from public.click_purpose
         where click_id = v_click and purpose = 'public';
        raise exception 'CASE C FAILED: a direct delete of a purpose row succeeded';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%immutable%',
                'CASE C: expected the immutable error, got: ' || v_err;
    end;

    select count(*) into v_count from public.click_purpose where click_id = v_click;
    assert v_count = 2,
        'CASE C: the purpose set must still hold 2 rows after a rejected delete, got: ' || v_count;
    raise notice 'CASE C passed: a direct DELETE raises; the set is unchanged.';

    -- =====================================================================
    -- CASE D — deleting the parent CLICK cascades: the delete SUCCEEDS and the
    -- purposes go with it. Proves the trigger allows a cascade (depth >= 2) while
    -- cases B/C prove it blocks direct DML (depth 1).
    -- =====================================================================
    v_doomed := public.create_click(
        'AAAA', 'peer', array['internal_publication']::public.click_purpose_kind[]);
    select count(*) into v_count from public.click_purpose where click_id = v_doomed;
    assert v_count = 1, 'CASE D pre: the doomed Click should have 1 purpose, got: ' || v_count;

    -- This must NOT raise. If the immutability trigger wrongly blocked the FK cascade, this
    -- delete would fail and a Click could never be deleted once it declared a purpose.
    delete from public.click where id = v_doomed;

    select count(*) into v_count from public.click_purpose where click_id = v_doomed;
    assert v_count = 0,
        'CASE D: the purposes must be cascade-deleted with their Click, got: ' || v_count;
    raise notice 'CASE D passed: deleting the parent Click cascades; purposes die with their Click.';

    -- =====================================================================
    -- CASE E — get_click_purposes returns the set to a MEMBER, refuses a NON-MEMBER.
    -- =====================================================================
    select array_agg(g.purpose order by g.purpose) into v_purposes
      from public.get_click_purposes(v_click) g;
    assert v_purposes = array['group_stream', 'public']::public.click_purpose_kind[],
        'CASE E: a member should read {group_stream, public}, got: ' || coalesce(v_purposes::text, 'NULL');

    -- The outsider holds no membership of v_click, so the read is refused fail-loud.
    perform pg_temp.become(v_outsider);
    begin
        perform * from public.get_click_purposes(v_click);
        raise exception 'CASE E FAILED: a non-member read the purpose set';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not a member%',
                'CASE E: expected the not-a-member error, got: ' || v_err;
    end;
    raise notice 'CASE E passed: get_click_purposes serves a member and refuses a non-member.';

    -- =====================================================================
    -- CASE F — an EMPTY purpose array yields an EMPTY set (the family / pre-#817
    -- default, and the permanent state of every pre-0078 Click per §10).
    -- =====================================================================
    perform pg_temp.become(v_admin);
    v_empty := public.create_click('AAAA', 'family');   -- 2-arg call: p_purposes defaults to '{}'

    select count(*) into v_count from public.click_purpose where click_id = v_empty;
    assert v_count = 0,
        'CASE F: a Click created with no purposes must have an empty set, got: ' || v_count;

    -- And the read-back agrees: a member gets zero rows, not an error.
    select count(*) into v_count from public.get_click_purposes(v_empty) g;
    assert v_count = 0,
        'CASE F: get_click_purposes must return zero rows for an empty set, got: ' || v_count;
    raise notice 'CASE F passed: an empty purpose array yields an empty, readable set.';

    raise notice 'ALL CASES PASSED (0078 click purpose set: write-once, immutable, cascade-safe, member-gated).';
end$$;

rollback;
