-- 0064_request_outcome_notifications.test.sql
--
-- Transactional contract test for request-outcome APNs enqueue on approve/reject paths.
-- Run against a throwaway Supabase branch database after migrations through 0064:
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0064_request_outcome_notifications.test.sql
--
-- ---------------------------------------------------------------------------------------------
-- ONE FRESH PRINCIPAL PER CASE — WHY THE FIXTURE IS SHAPED THIS WAY
-- ---------------------------------------------------------------------------------------------
-- This fixture used to reuse a SINGLE member account across all five cases, letting membership and
-- capture_request_state accumulate from one case into the next. That hid two broken cases behind a
-- third, for three weeks:
--
--   * CASE C left the member at capture_request_state = 'approved'. CASE D then re-called
--     request_capture, which by design only moves out of ('none','declined') — see migration
--     0058_capture_request_and_approve.sql — so the re-request was a SILENT NO-OP. The state stayed
--     'approved', decline_capture (which acts only on an outstanding 'requested') matched zero rows,
--     and nothing was enqueued. CASE D had therefore NEVER passed: the request-state gate landed in
--     migration 0058 on 2026-06-30, and this test was written on 2026-07-04 already against it.
--   * CASE E was broken the same way and was HIDDEN behind D's abort: it re-joined an ALREADY-ACTIVE
--     member (join_click leaves an active membership untouched, so the member stayed 'active') and
--     then expected remove_member to notify — but remove_member only enqueues
--     member-request-rejected when the PRIOR state was 'pending'.
--
-- Neither was a defect in decline_capture or remove_member. Both functions were correct; the fixture
-- never established their preconditions. So each case now seeds its OWN principal, with no state
-- carried in from any earlier case, and each case ASSERTS ITS PRECONDITION before exercising the
-- function under test. A precondition that silently fails to hold is exactly how these two cases
-- went dark, so a broken fixture now fails loudly on the precondition instead of passing vacuously
-- or reporting a misleading "expected one delivery, found 0".
--
-- CASES A and B deliberately share one principal: B is the IDEMPOTENCY of A's admit, so it must run
-- against the very membership A just admitted.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

-- Seed one fresh member principal and leave it PENDING on the Click: auth.users + account row, a
-- registered push token (deliveries are only enqueued for accounts that have one -- see
-- _enqueue_approval_notification_for_account), and a join. Leaves the session BECOME'd as the new
-- principal. Each case calls this for its own account so no state leaks between cases.
create or replace function pg_temp.seed_pending_member(
    p_account_id uuid,
    p_email      text,
    p_token_hex  text,
    p_invite     text
) returns void
language plpgsql as $$
begin
    insert into auth.users (id, email) values (p_account_id, p_email);
    insert into public.account (id, auth_ref) values (p_account_id, p_email);

    perform pg_temp.become(p_account_id);
    perform public.upsert_push_token(p_token_hex, 'sandbox', 'camera.myclick.ios.dev');
    perform public.join_click(p_invite);
end;
$$;

do $$
declare
    v_admin       uuid := gen_random_uuid();
    -- One fresh principal per case (A and B share one -- B is A's idempotency check).
    v_member_ab   uuid := gen_random_uuid();
    v_member_c    uuid := gen_random_uuid();
    v_member_d    uuid := gen_random_uuid();
    v_member_e    uuid := gen_random_uuid();
    v_click       uuid := gen_random_uuid();
    v_invite      text;
    v_count       integer;
    v_reqstate    text;
    v_mstate      public.membership_state;
begin
    insert into auth.users (id, email) values (v_admin, 'outcome-admin@test.local');
    insert into public.account (id, auth_ref) values (v_admin, 'outcome-admin@test.local');

    insert into public.click (id, name, category)
    values (v_click, 'Click', 'peer');

    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_admin, v_click, true, true, 'active');

    perform pg_temp.become(v_admin);
    perform public.upsert_push_token('001122aabbcc', 'sandbox', 'camera.myclick.ios.dev');
    -- One invite serves every case: invite.max_uses is NULL (unlimited) and each case joins under a
    -- DIFFERENT account, so membership is minted fresh per principal.
    v_invite := public.create_invite(v_click);

    -- =====================================================================
    -- CASE A — admit_member enqueues member-request-approved to the requester.
    -- =====================================================================
    perform pg_temp.seed_pending_member(v_member_ab, 'outcome-member-ab@test.local', 'aabbccddee00', v_invite);

    -- PRECONDITION: admit_member only acts on a PENDING membership.
    select state into v_mstate from public.membership
     where click_id = v_click and account_id = v_member_ab;
    assert v_mstate = 'pending',
        'CASE A PRECONDITION: the member must be pending before admit_member, got: ' || v_mstate;

    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_ab);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member_ab
       and kind = 'member-request-approved'
       and click_id = v_click
       and state = 'pending';

    assert v_count = 1,
        'CASE A FAILED: expected one member-request-approved delivery for requester, found ' || v_count;

    -- =====================================================================
    -- CASE B — an idempotent re-admit must not stack duplicate outcome deliveries.
    -- Shares CASE A's principal on purpose: this is the idempotency of that admit.
    -- =====================================================================
    perform public.admit_member(v_click, v_member_ab);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member_ab
       and kind = 'member-request-approved'
       and click_id = v_click;

    assert v_count = 1,
        'CASE B FAILED: idempotent admit stacked duplicate member-request-approved deliveries';

    -- =====================================================================
    -- CASE C — approve_capture enqueues capture-request-approved to the requester.
    -- =====================================================================
    perform pg_temp.seed_pending_member(v_member_c, 'outcome-member-c@test.local', 'aabbccddee01', v_invite);

    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_c);

    perform pg_temp.become(v_member_c);
    perform public.request_capture(v_click);

    -- PRECONDITION: approve_capture grants only on an OUTSTANDING request (migration 0058). This
    -- account is fresh, so request_capture moved it none -> requested.
    select capture_request_state into v_reqstate from public.membership
     where click_id = v_click and account_id = v_member_c;
    assert v_reqstate = 'requested',
        'CASE C PRECONDITION: capture_request_state must be requested before approve_capture, got: ' || v_reqstate;

    perform pg_temp.become(v_admin);
    perform public.approve_capture(v_click, v_member_c);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member_c
       and kind = 'capture-request-approved'
       and click_id = v_click
       and request_id = v_member_c
       and state = 'pending';

    assert v_count = 1,
        'CASE C FAILED: expected one capture-request-approved delivery for requester, found ' || v_count;

    -- =====================================================================
    -- CASE D — decline_capture enqueues capture-request-rejected to the requester.
    -- Its own principal: a member who has requested the photographer role and NEVER been
    -- approved. Reusing CASE C's member left them at 'approved', where request_capture is a
    -- no-op and decline_capture matches nothing -- the bug that hid this case.
    -- =====================================================================
    perform pg_temp.seed_pending_member(v_member_d, 'outcome-member-d@test.local', 'aabbccddee02', v_invite);

    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_d);

    perform pg_temp.become(v_member_d);
    perform public.request_capture(v_click);

    -- PRECONDITION: decline_capture acts ONLY on an outstanding 'requested' (migration 0058).
    select capture_request_state into v_reqstate from public.membership
     where click_id = v_click and account_id = v_member_d;
    assert v_reqstate = 'requested',
        'CASE D PRECONDITION: capture_request_state must be requested before decline_capture, got: ' || v_reqstate;

    perform pg_temp.become(v_admin);
    perform public.decline_capture(v_click, v_member_d);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member_d
       and kind = 'capture-request-rejected'
       and click_id = v_click
       and request_id = v_member_d
       and state = 'pending';

    assert v_count = 1,
        'CASE D FAILED: expected one capture-request-rejected delivery for requester, found ' || v_count;

    -- =====================================================================
    -- CASE E — remove_member on a PENDING join enqueues member-request-rejected.
    -- Its own principal, left PENDING (never admitted): remove_member only notifies when the
    -- prior state was 'pending'. Re-joining an already-active member -- what this case used to
    -- do -- leaves them 'active' and enqueues nothing.
    -- =====================================================================
    perform pg_temp.seed_pending_member(v_member_e, 'outcome-member-e@test.local', 'aabbccddee03', v_invite);

    -- PRECONDITION: the join must be OUTSTANDING (pending) for a removal to be a REJECTION.
    select state into v_mstate from public.membership
     where click_id = v_click and account_id = v_member_e;
    assert v_mstate = 'pending',
        'CASE E PRECONDITION: the member must still be pending for remove_member to reject a join, got: ' || v_mstate;

    perform pg_temp.become(v_admin);
    perform public.remove_member(v_click, v_member_e);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member_e
       and kind = 'member-request-rejected'
       and click_id = v_click
       and state = 'pending';

    assert v_count = 1,
        'CASE E FAILED: expected one member-request-rejected delivery for requester, found ' || v_count;

    raise notice 'PASS 0064: request-outcome notification enqueue assertions passed';
end $$;

rollback;
