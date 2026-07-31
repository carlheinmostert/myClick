-- 0042_consent_gating.test.sql
--
-- Phase-1 privacy-contract coverage for issue #375 — the consent / admin gates
-- across migrations 0007 (approve_optin, propose_capture, accept_capture) and
-- 0026 (admit_member, capture-eligibility by ACL). NOT a migration. Run against a
-- throwaway Supabase BRANCH after 0001-0034 are applied. Single transaction,
-- ROLLBACK at end.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0042_consent_gating.test.sql
--
-- The contract under test (data-model.md §7.4 / §7.5, ADR-0011/ADR-0012):
--   A. approve_optin is ADMIN-gated. A NON-ADMIN member caller RAISES, and the
--      opt-in is UNCHANGED by the rejected call (it sits at 'approved', where
--      opt_in_person minted it — see the CASE A note on ADR-0018).
--   B. admit_member is ADMIN-gated. A NON-ADMIN member caller RAISES, and the
--      pending member stays 'pending' (never silently admitted).
--   C. TWO-SIDED CAPTURE GRANT. In a school (asymmetric) Click, an admitted
--      member's can_capture is FALSE after admission and STILL FALSE after the
--      admin's propose_capture alone. It flips TRUE only after the member's own
--      accept_capture — the proposal half does not grant the right.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();    -- school-Click creator/admin
    v_member  uuid := gen_random_uuid();    -- an admitted ordinary (non-admin) member
    v_click   uuid;
    v_invite  text;
    v_person  uuid := gen_random_uuid();     -- the admin's child, opted into the Click
    v_optin   uuid;
    v_sub     uuid := gen_random_uuid();     -- a paid subscription funding a seat
    v_lic     uuid := gen_random_uuid();     -- a paid licence owned by v_member (so accept_capture passes)
    v_err     text;
    v_state   public.optin_state;
    v_mstate  public.membership_state;
    v_cancap  boolean;
begin
    -- ---- Seed two principals ----
    insert into auth.users (id, email) values
        (v_admin,  'admin@test.local'),
        (v_member, 'member@test.local');

    perform pg_temp.become(v_admin);  perform public.create_account('admin@test.local');
    perform pg_temp.become(v_member); perform public.create_account('member@test.local');

    -- Admin creates a SCHOOL (asymmetric) Click and admits v_member as a non-admin.
    perform pg_temp.become(v_admin);
    v_click := public.create_click(encode('sealed-name'::bytea, 'base64'), 'school');
    v_invite := public.create_invite(v_click);

    perform pg_temp.become(v_member); perform public.join_click(v_invite);   -- -> pending

    -- Admin's own child, opted into the Click. Under ADR-0018 / migration 0053 the
    -- guardian's opt-in is IMMEDIATE: this mints state='approved' directly.
    perform pg_temp.become(v_admin);
    perform public.create_person(v_person, encode('sealed-name'::bytea, 'base64'), false, null);
    -- consent_ref MUST be NULL (migration 0025 rejects free-text consent PII).
    v_optin := public.opt_in_person(v_click, v_person, null);

    -- =====================================================================
    -- CASE A — a NON-ADMIN member cannot approve an opt-in (raises); the opt-in
    -- state is UNCHANGED by the rejected call.
    -- v_member is still 'pending' here, but approve_optin gates on is_admin (active
    -- admin). Use v_member who is definitively NOT an admin.
    --
    -- WHY THE TRAILING ASSERT SAYS 'approved' AND NOT 'pending' (contract change,
    -- 2026-06-27): ADR-0018 ("Guardian opt-in is immediate; admin curates by
    -- removal", migration 0053_immediate_optin_admin_remove.sql) made opt_in_person
    -- mint 'approved' directly, so there is no 'pending' opt-in to observe here any
    -- more. The GATE being tested is unchanged and still fires — approve_optin still
    -- raises 'caller is not an admin' for a non-admin. What this assert checks is that
    -- the rejected call CHANGED NOTHING: the state after the raise is exactly the
    -- state before it. approve_optin itself is retained deliberately (ADR-0018 keeps
    -- it as the input side of a deferred, off-by-default per-Click strict gate), so
    -- its admin gate stays worth testing.
    -- =====================================================================
    perform pg_temp.become(v_member);
    begin
        perform public.approve_optin(v_optin);
        raise exception 'CASE A FAILED: a non-admin approved an opt-in';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not an admin%',
                'CASE A: expected the not-an-admin error, got: ' || v_err;
    end;
    select state into v_state from public.optin where id = v_optin;
    assert v_state = 'approved',
        'CASE A: the opt-in must be UNCHANGED after a rejected approve (ADR-0018: opt_in_person mints approved), got: ' || v_state;
    raise notice 'CASE A passed: approve_optin is admin-gated; the rejected call left the opt-in state unchanged.';

    -- =====================================================================
    -- CASE B — a NON-ADMIN member cannot admit a member (raises); stays pending.
    -- =====================================================================
    perform pg_temp.become(v_member);
    begin
        perform public.admit_member(v_click, v_member);
        raise exception 'CASE B FAILED: a non-admin admitted a member';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%not an admin%',
                'CASE B: expected the not-an-admin error, got: ' || v_err;
    end;
    select state into v_mstate from public.membership
     where click_id = v_click and account_id = v_member;
    assert v_mstate = 'pending', 'CASE B: the member must remain pending after a rejected admit';
    raise notice 'CASE B passed: admit_member is admin-gated; member stays pending.';

    -- ---- Now the admin admits v_member legitimately ----
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member);

    -- After admission to a SCHOOL (asymmetric) Click, can_capture is FALSE.
    select state, can_capture into v_mstate, v_cancap from public.membership
     where click_id = v_click and account_id = v_member;
    assert v_mstate = 'active', 'CASE C pre: admitted member should be active';
    assert v_cancap = false,
        'CASE C pre: a school-Click member must be admitted with can_capture = false (asymmetric ACL)';

    -- Seed a PAID licence owned by v_member so accept_capture''s licence rule passes
    -- (paid photographer -> any Click). This isolates the test on the CONSENT
    -- mechanics, not billing.
    insert into public.subscription (id, owner_id, provider, external_ref, paid_seat_count, tier)
    values (v_sub, v_member, 'apple_iap', 'ext-ref-test', 1, 'pro');
    insert into public.licence (id, kind, owner_id, assignee_id, subscription_id)
    values (v_lic, 'paid', v_member, v_member, v_sub);

    -- AND AGE OUT THE SIGNUP TRIAL, or the paid seat above is decoration. ADR-0042
    -- made the free_personal licence create_account mints at signup a time-limited
    -- PHOTOGRAPHER licence that applies to ANY Click, school ones included. So
    -- v_member would pass accept_capture on that arm alone and CASE C would stay
    -- green even if the paid seat were never seeded and the licence rule were
    -- deleted. This is a CONSENT test, and it can only be a consent test if the
    -- licence half is settled and unambiguous — which means exactly one licence
    -- answering, the paid one. Not restored afterwards: CASE C is the last case in
    -- this file.
    update public.licence l
       set created_at = now() - (public._signup_trial_window() + interval '1 day')
     where l.kind = 'free_personal' and l.owner_id = v_member;

    -- =====================================================================
    -- CASE C — two-sided capture grant. propose alone does NOT flip can_capture;
    -- only the member''s accept does.
    -- =====================================================================
    -- Admin proposes the photographer role (the admin half).
    perform pg_temp.become(v_admin);
    perform public.propose_capture(v_click, v_member);

    -- STILL false after propose-only (the proposal does not grant the right).
    select can_capture into v_cancap from public.membership
     where click_id = v_click and account_id = v_member;
    assert v_cancap = false,
        'CASE C: can_capture must stay FALSE after propose_capture alone (member has not accepted)';

    -- The member accepts (the member half) -> can_capture flips true.
    perform pg_temp.become(v_member);
    perform public.accept_capture(v_click);

    select can_capture into v_cancap from public.membership
     where click_id = v_click and account_id = v_member;
    assert v_cancap = true,
        'CASE C: can_capture must be TRUE only after the member''s own accept_capture';
    raise notice 'CASE C passed: two-sided capture grant — propose alone is not enough; accept flips it.';

    raise notice 'ALL CASES PASSED (0007/0026 consent + admin gates + two-sided capture).';
end$$;

rollback;
