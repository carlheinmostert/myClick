-- 0055_receive_scope_category_default.test.sql
--
-- Coverage for the RECEIVE-SCOPE CATEGORY DEFAULT — migration 0055's change to the two
-- membership-minting RPCs (create_click for the founder, join_click for a joiner) so a NEW
-- member's receive_scope follows the Click category. NOT a migration (it lives outside
-- supabase/migrations/, so it never auto-applies). Run against a throwaway Supabase BRANCH
-- database AFTER 0001-0055 are applied (it needs the real auth.users table + auth.uid()
-- claim resolution that 0012 wires). Everything runs inside a single transaction that ROLLS
-- BACK at the end, so it leaves no residue.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0055_receive_scope_category_default.test.sql
--
-- NOTE: this test's logic was RUN against staging at authoring time via an equivalent inline
-- DO block (transactional, rolled back) — all five assertions passed. It seeds principals by
-- DIRECT insert into auth.users + public.account (rather than create_account, whose signature
-- now takes an identity pubkey it validates) to keep the test self-contained.
--
-- The contract under test (migration 0055; data-model.md §7.4):
--   A. create_click sets the FOUNDER's receive_scope by category: peer -> 'all', school -> 'mine',
--      family -> 'mine'.
--   B. join_click sets a FRESH joiner's receive_scope by category: peer -> 'all', school -> 'mine'.
--   (The column DEFAULT 'mine' (0052) remains the backstop; a re-joining member keeps their prior
--    scope — the conflict path updates only state. Those are asserted by the migration's design,
--    not re-exercised here.)

begin;

do $$
declare
    v_admin  uuid := gen_random_uuid();   -- founder / inviter
    v_joiner uuid := gen_random_uuid();   -- a second account that joins by invite
    v_peer   uuid;
    v_school uuid;
    v_family uuid;
    v_inv    uuid;
    v_scope  public.receive_scope;
begin
    -- ---- Seed two real principals (auth.users + account, FK-satisfied) ----
    insert into auth.users (id, email) values
        (v_admin,  'rs_admin@test.local'),
        (v_joiner, 'rs_joiner@test.local');
    insert into public.account (id, auth_ref) values
        (v_admin,  'rs_admin@test.local'),
        (v_joiner, 'rs_joiner@test.local');

    -- Drive auth.uid() to the founder.
    perform set_config('request.jwt.claim.sub', v_admin::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin::text)::text, true);

    -- A. create_click founder defaults --------------------------------------
    v_peer := public.create_click('AAAA', 'peer');
    select receive_scope into v_scope from public.membership where account_id = v_admin and click_id = v_peer;
    if v_scope is distinct from 'all' then
        raise exception 'FAIL A: peer founder receive_scope = % (want all)', v_scope;
    end if;

    v_school := public.create_click('AAAA', 'school');
    select receive_scope into v_scope from public.membership where account_id = v_admin and click_id = v_school;
    if v_scope is distinct from 'mine' then
        raise exception 'FAIL A: school founder receive_scope = % (want mine)', v_scope;
    end if;

    v_family := public.create_click('AAAA', 'family');
    select receive_scope into v_scope from public.membership where account_id = v_admin and click_id = v_family;
    if v_scope is distinct from 'mine' then
        raise exception 'FAIL A: family founder receive_scope = % (want mine)', v_scope;
    end if;

    -- B. join_click joiner defaults -----------------------------------------
    insert into public.invite (click_id, created_by, expiry)
        values (v_peer, v_admin, now() + interval '1 day') returning id into v_inv;
    perform set_config('request.jwt.claim.sub', v_joiner::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_joiner::text)::text, true);
    perform public.join_click(v_inv::text);
    select receive_scope into v_scope from public.membership where account_id = v_joiner and click_id = v_peer;
    if v_scope is distinct from 'all' then
        raise exception 'FAIL B: peer joiner receive_scope = % (want all)', v_scope;
    end if;

    perform set_config('request.jwt.claim.sub', v_admin::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin::text)::text, true);
    insert into public.invite (click_id, created_by, expiry)
        values (v_school, v_admin, now() + interval '1 day') returning id into v_inv;
    perform set_config('request.jwt.claim.sub', v_joiner::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_joiner::text)::text, true);
    perform public.join_click(v_inv::text);
    select receive_scope into v_scope from public.membership where account_id = v_joiner and click_id = v_school;
    if v_scope is distinct from 'mine' then
        raise exception 'FAIL B: school joiner receive_scope = % (want mine)', v_scope;
    end if;

    raise notice 'PASS 0055: all 5 receive_scope category-default assertions passed';
end $$;

rollback;
