-- 0064_request_outcome_notifications.test.sql
--
-- Transactional contract test for request-outcome APNs enqueue on approve/reject paths.
-- Run against a throwaway Supabase branch database after migrations through 0064:
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0064_request_outcome_notifications.test.sql

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin       uuid := gen_random_uuid();
    v_member      uuid := gen_random_uuid();
    v_click       uuid := gen_random_uuid();
    v_invite      text;
    v_count       integer;
begin
    insert into auth.users (id, email) values
        (v_admin,  'outcome-admin@test.local'),
        (v_member, 'outcome-member@test.local');

    insert into public.account (id, auth_ref) values
        (v_admin,  'outcome-admin@test.local'),
        (v_member, 'outcome-member@test.local');

    insert into public.click (id, name, category)
    values (v_click, 'Click', 'peer');

    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_admin, v_click, true, true, 'active');

    perform pg_temp.become(v_admin);
    perform public.upsert_push_token('001122aabbcc', 'sandbox', 'camera.myclick.ios.dev');
    v_invite := public.create_invite(v_click);

    perform pg_temp.become(v_member);
    perform public.upsert_push_token('aabbccddee00', 'sandbox', 'camera.myclick.ios.dev');
    perform public.join_click(v_invite);

    -- CASE A: admit_member enqueues member-request-approved to the requester.
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member
       and kind = 'member-request-approved'
       and click_id = v_click
       and state = 'pending';

    assert v_count = 1,
        'CASE A FAILED: expected one member-request-approved delivery for requester, found ' || v_count;

    -- Idempotent admit must not stack duplicate outcome deliveries.
    perform public.admit_member(v_click, v_member);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member
       and kind = 'member-request-approved'
       and click_id = v_click;

    assert v_count = 1,
        'CASE B FAILED: idempotent admit stacked duplicate member-request-approved deliveries';

    -- CASE C: approve_capture enqueues capture-request-approved to the requester.
    perform pg_temp.become(v_member);
    perform public.request_capture(v_click);

    perform pg_temp.become(v_admin);
    perform public.approve_capture(v_click, v_member);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member
       and kind = 'capture-request-approved'
       and click_id = v_click
       and request_id = v_member
       and state = 'pending';

    assert v_count = 1,
        'CASE C FAILED: expected one capture-request-approved delivery for requester, found ' || v_count;

    -- CASE D: decline_capture enqueues capture-request-rejected to the requester.
    perform pg_temp.become(v_member);
    perform public.request_capture(v_click);

    perform pg_temp.become(v_admin);
    perform public.decline_capture(v_click, v_member);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member
       and kind = 'capture-request-rejected'
       and click_id = v_click
       and request_id = v_member
       and state = 'pending';

    assert v_count = 1,
        'CASE D FAILED: expected one capture-request-rejected delivery for requester, found ' || v_count;

    -- CASE E: remove_member on a pending join enqueues member-request-rejected to the requester.
    perform pg_temp.become(v_member);
    perform public.join_click(v_invite);

    perform pg_temp.become(v_admin);
    perform public.remove_member(v_click, v_member);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member
       and kind = 'member-request-rejected'
       and click_id = v_click
       and state = 'pending';

    assert v_count = 1,
        'CASE E FAILED: expected one member-request-rejected delivery for requester, found ' || v_count;

    raise notice 'PASS 0064: request-outcome notification enqueue assertions passed';
end $$;

rollback;
