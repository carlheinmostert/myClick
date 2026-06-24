-- 0044_guardianship_request_gating.test.sql
--
-- Phase-1 privacy-contract coverage for issue #375 — the co-guardianship request
-- guards in migration 0034 (request_guardianship, list_guardianship_requests_for_me,
-- accept_guardianship_request). NOT a migration. Run against a throwaway Supabase
-- BRANCH after 0001-0034 are applied. Single transaction, ROLLBACK at end.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0044_guardianship_request_gating.test.sql
--
-- The contract under test (data-model.md §7.3 [2] / ADR-0015, migration 0034):
--   A. request_guardianship is CLICK-SCOPED. A caller who is NOT an active member
--      of the Click the child is opted into RAISES — a stranger cannot request
--      co-guardianship across a Click boundary.
--   B. A NON-GUARDIAN cannot enumerate the canonical guardian's inbox:
--      list_guardianship_requests_for_me returns NOTHING to an account that does
--      not guard the child — the requester never learns who the real guardian is.
--   C. The canonical guardian DOES see the pending request (positive control),
--      and accept_guardianship_request by a NON-GUARDIAN raises.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_owner    uuid := gen_random_uuid();   -- the child's primary guardian + Click admin
    v_member   uuid := gen_random_uuid();   -- an admitted member of the Click (legit requester)
    v_stranger uuid := gen_random_uuid();   -- NOT a member of the Click
    v_click    uuid;
    v_invite   text;
    v_person   uuid := gen_random_uuid();    -- the child, opted into the Click
    v_optin    uuid;
    v_request  uuid;
    v_err      text;
    v_count    int;
begin
    -- ---- Seed three principals ----
    insert into auth.users (id, email) values
        (v_owner,    'owner@test.local'),
        (v_member,   'member@test.local'),
        (v_stranger, 'stranger@test.local');

    perform pg_temp.become(v_owner);    perform public.create_account('owner@test.local');
    perform pg_temp.become(v_member);   perform public.create_account('member@test.local');
    perform pg_temp.become(v_stranger); perform public.create_account('stranger@test.local');

    -- Owner creates a peer Click, admits v_member; v_stranger never joins.
    perform pg_temp.become(v_owner);
    v_click  := public.create_click(encode('sealed-name'::bytea, 'base64'), 'peer');
    v_invite := public.create_invite(v_click);

    perform pg_temp.become(v_member); perform public.join_click(v_invite);
    perform pg_temp.become(v_owner);  perform public.admit_member(v_click, v_member);

    -- Owner's child, opted into the Click and approved (so it is on the roster the
    -- member legitimately sees — the duplicate-detection scope of ADR-0015).
    perform public.create_person(v_person, encode('sealed-name'::bytea, 'base64'), false, null);
    -- consent_ref MUST be NULL (migration 0025 rejects free-text consent PII).
    v_optin := public.opt_in_person(v_click, v_person, null);
    perform public.approve_optin(v_optin);

    -- =====================================================================
    -- CASE A — a NON-MEMBER of the Click cannot request co-guardianship (raises).
    -- =====================================================================
    perform pg_temp.become(v_stranger);
    begin
        perform public.request_guardianship(v_person, v_click);
        raise exception 'CASE A FAILED: a non-member requested co-guardianship';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not an active member%',
                'CASE A: expected the not-an-active-member error, got: ' || v_err;
    end;
    select count(*) into v_count from public.guardianship_request
     where person_id = v_person and requester_account_id = v_stranger;
    assert v_count = 0, 'CASE A: no request row should exist for the rejected stranger';
    raise notice 'CASE A passed: request_guardianship is click-scoped (non-member raises).';

    -- ---- The legit member raises a real request (positive setup) ----
    perform pg_temp.become(v_member);
    v_request := public.request_guardianship(v_person, v_click);
    assert v_request is not null, 'setup: the member''s request should mint a pending request';

    -- =====================================================================
    -- CASE B — a NON-GUARDIAN cannot enumerate the canonical guardian's inbox.
    -- The requester (v_member) is NOT a guardian of the child, so their own
    -- "requests for me" inbox is EMPTY — they never learn who the guardian is.
    -- A stranger likewise sees nothing.
    -- =====================================================================
    perform pg_temp.become(v_member);
    select count(*) into v_count from public.list_guardianship_requests_for_me();
    assert v_count = 0,
        'CASE B: a non-guardian (the requester) must see NO rows in the guardian inbox';

    perform pg_temp.become(v_stranger);
    select count(*) into v_count from public.list_guardianship_requests_for_me();
    assert v_count = 0,
        'CASE B: a stranger must see NO rows in the guardian inbox';
    raise notice 'CASE B passed: a non-guardian cannot enumerate the canonical guardian.';

    -- =====================================================================
    -- CASE C — positive control: the canonical guardian DOES see the request;
    -- and a non-guardian cannot accept it (raises).
    -- =====================================================================
    perform pg_temp.become(v_owner);
    select count(*) into v_count
      from public.list_guardianship_requests_for_me() r
     where r.person_id = v_person and r.requester_account_id = v_member;
    assert v_count = 1,
        'CASE C: the canonical guardian must see exactly the pending request over their child';

    -- A non-guardian (stranger) cannot accept the request.
    perform pg_temp.become(v_stranger);
    begin
        perform public.accept_guardianship_request(v_request);
        raise exception 'CASE C FAILED: a non-guardian accepted a guardianship request';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not a guardian%',
                'CASE C: expected the not-a-guardian error, got: ' || v_err;
    end;
    -- The requester still holds no guardianship.
    select count(*) into v_count from public.guardianship
     where person_id = v_person and account_id = v_member;
    assert v_count = 0, 'CASE C: the requester must still hold no guardianship after a rejected accept';
    raise notice 'CASE C passed: guardian sees the request; a non-guardian cannot accept it.';

    raise notice 'ALL CASES PASSED (0034 request_guardianship click-scope + guardian-inbox gating).';
end$$;

rollback;
