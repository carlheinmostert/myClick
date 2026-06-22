-- 0030_guardian_proposal_gating.test.sql
--
-- Executable verification for the migration-0030 two-sided-consent fix. NOT a
-- migration (it lives outside supabase/migrations/, so it never auto-applies).
-- Run it against a throwaway Supabase BRANCH database AFTER 0001-0030 are applied
-- (it needs the real auth.users table + auth.uid() claim resolution that 0012
-- wires). Everything runs inside a single transaction that ROLLS BACK at the end,
-- so it leaves no residue.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0030_guardian_proposal_gating.test.sql
--
-- It drives auth.uid() the same way GoTrue does: by setting the JWT `sub` claim
-- on the session (set_config('request.jwt.claim.sub', <uuid>, true)). A helper
-- below flips the "current caller" between the three principals.
--
-- Cases (the security contract of migration 0030):
--   A. Attacker self-mint is BLOCKED. accept_guardian with NO matching pending
--      proposal raises, and mints nothing. (This is the bug 0006 had.)
--   B. A non-guardian CANNOT propose. propose_guardian by a stranger raises.
--   C. The real flow WORKS and consumes. owner proposes co-parent; co-parent
--      accepts; an active 'co' guardianship exists and the proposal is consumed
--      (state='accepted'); a second accept is a no-op (idempotent).

begin;

-- Local helper: become a given principal for subsequent RPC calls.
create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_owner    uuid := gen_random_uuid();  -- existing (primary) guardian of the child
    v_coparent uuid := gen_random_uuid();  -- legitimately proposed co-guardian
    v_attacker uuid := gen_random_uuid();  -- a stranger with no relationship to the child
    v_person   uuid := gen_random_uuid();  -- the child
    v_err      text;
    v_count    int;
begin
    -- ---- Seed three real principals (auth.users + account, FK-satisfied) ----
    insert into auth.users (id, email) values
        (v_owner,    'owner@test.local'),
        (v_coparent, 'coparent@test.local'),
        (v_attacker, 'attacker@test.local');

    perform pg_temp.become(v_owner);
    perform public.create_account('owner@test.local');
    perform pg_temp.become(v_coparent);
    perform public.create_account('coparent@test.local');
    perform pg_temp.become(v_attacker);
    perform public.create_account('attacker@test.local');

    -- Owner creates the child (becomes its primary guardian; create_person mints
    -- the caller's own primary guardianship — the one legitimate self-mint path).
    perform pg_temp.become(v_owner);
    -- create_person signature is (id, display_name_ciphertext, is_self, age_band_ciphertext)
    -- after migration 0025; a base64 placeholder ciphertext is fine for this test.
    perform public.create_person(v_person, encode('sealed-name'::bytea, 'base64'), false, null);

    -- =====================================================================
    -- CASE A — attacker self-mint with NO proposal must FAIL and mint nothing.
    -- =====================================================================
    perform pg_temp.become(v_attacker);
    begin
        perform public.accept_guardian(v_person);
        raise exception 'CASE A FAILED: accept_guardian succeeded with no pending proposal (self-mint not blocked)';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%no pending guardian proposal%',
                'CASE A: expected the no-pending-proposal error, got: ' || v_err;
    end;
    select count(*) into v_count
      from public.guardianship g
     where g.person_id = v_person and g.account_id = v_attacker;
    assert v_count = 0, 'CASE A: attacker must NOT have a guardianship row';
    raise notice 'CASE A passed: self-mint with no proposal is blocked, nothing minted.';

    -- =====================================================================
    -- CASE B — a non-guardian cannot propose a co-guardian.
    -- =====================================================================
    perform pg_temp.become(v_attacker);
    begin
        perform public.propose_guardian(v_person, v_coparent);
        raise exception 'CASE B FAILED: a non-guardian was allowed to propose';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not a guardian%',
                'CASE B: expected the not-a-guardian error, got: ' || v_err;
    end;
    select count(*) into v_count from public.guardian_proposal
     where person_id = v_person;
    assert v_count = 0, 'CASE B: no proposal row should exist after a rejected propose';
    raise notice 'CASE B passed: a non-guardian cannot propose.';

    -- =====================================================================
    -- CASE C — the real flow: owner proposes, co-parent accepts, proposal consumed.
    -- =====================================================================
    -- Owner (a guardian) proposes the co-parent. Writes a pending proposal.
    perform pg_temp.become(v_owner);
    perform public.propose_guardian(v_person, v_coparent);

    select count(*) into v_count from public.guardian_proposal
     where person_id = v_person and proposed_account_id = v_coparent and state = 'pending';
    assert v_count = 1, 'CASE C: exactly one pending proposal should exist after propose';

    -- A WRONG account (the attacker) still cannot accept the co-parent's proposal.
    perform pg_temp.become(v_attacker);
    begin
        perform public.accept_guardian(v_person);
        raise exception 'CASE C FAILED: attacker accepted a proposal addressed to the co-parent';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%no pending guardian proposal%',
                'CASE C: attacker accept should hit no-proposal error, got: ' || v_err;
    end;
    select count(*) into v_count from public.guardianship
     where person_id = v_person and account_id = v_attacker;
    assert v_count = 0, 'CASE C: attacker still has no guardianship';

    -- The named co-parent accepts. Mints the 'co' guardianship + consumes proposal.
    perform pg_temp.become(v_coparent);
    perform public.accept_guardian(v_person);

    select count(*) into v_count from public.guardianship
     where person_id = v_person and account_id = v_coparent and role = 'co';
    assert v_count = 1, 'CASE C: co-parent should now hold an active co-guardianship';

    select count(*) into v_count from public.guardian_proposal
     where person_id = v_person and proposed_account_id = v_coparent and state = 'accepted';
    assert v_count = 1, 'CASE C: the proposal should be consumed (state=accepted)';

    select count(*) into v_count from public.guardian_proposal
     where person_id = v_person and proposed_account_id = v_coparent and state = 'pending';
    assert v_count = 0, 'CASE C: no pending proposal should remain';

    -- A second accept is an idempotent no-op (already a guardian).
    perform public.accept_guardian(v_person);
    select count(*) into v_count from public.guardianship
     where person_id = v_person and account_id = v_coparent;
    assert v_count = 1, 'CASE C: re-accept is idempotent (still exactly one row)';

    raise notice 'CASE C passed: propose -> accept mints co-guardianship, consumes the proposal, idempotent re-accept.';

    raise notice 'ALL CASES PASSED (migration 0030 two-sided consent enforced).';
end$$;

rollback;
