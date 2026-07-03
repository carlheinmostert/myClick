-- 0063_approval_notification_delivery.test.sql
--
-- Transactional contract test for approval-required APNs delivery enqueue/claim.
-- Run against a throwaway Supabase branch database after migrations through 0063:
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0063_approval_notification_delivery.test.sql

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
    v_membership  uuid;
    v_delivery    uuid;
    v_count       integer;
begin
    insert into auth.users (id, email) values
        (v_admin,  'approval-admin@test.local'),
        (v_member, 'approval-member@test.local');

    insert into public.account (id, auth_ref) values
        (v_admin,  'approval-admin@test.local'),
        (v_member, 'approval-member@test.local');

    insert into public.click (id, name, category)
    values (v_click, 'Click', 'peer');

    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_admin, v_click, true, true, 'active');

    perform pg_temp.become(v_admin);
    perform public.upsert_push_token('001122aabbcc', 'sandbox', 'camera.myclick.ios.dev');
    v_invite := public.create_invite(v_click);

    -- CASE A: a new pending member enqueues one content-light member-request delivery for admins.
    perform pg_temp.become(v_member);
    v_membership := public.join_click(v_invite);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_admin
       and kind = 'member-request'
       and click_id = v_click
       and request_id = v_membership
       and state = 'pending';

    assert v_count = 1,
        'CASE A FAILED: expected one pending member-request delivery, found ' || v_count;

    -- Idempotent join retry must not stack duplicate live notifications.
    perform public.join_click(v_invite);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_admin
       and kind = 'member-request'
       and click_id = v_click
       and request_id = v_membership;

    assert v_count = 1,
        'CASE B FAILED: idempotent join stacked duplicate member-request deliveries';

    -- CASE C: a new photographer/capturer request enqueues one capture-request delivery.
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member);

    perform pg_temp.become(v_member);
    perform public.request_capture(v_click);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_admin
       and kind = 'capture-request'
       and click_id = v_click
       and request_id = v_member
       and state = 'pending';

    assert v_count = 1,
        'CASE C FAILED: expected one pending capture-request delivery, found ' || v_count;

    perform public.request_capture(v_click);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_admin
       and kind = 'capture-request'
       and click_id = v_click
       and request_id = v_member;

    assert v_count = 1,
        'CASE D FAILED: idempotent request_capture stacked duplicate capture-request deliveries';

    -- CASE E: the service-role claim/mark boundary exposes only APNs routing + opaque route ids.
    select delivery_id into v_delivery
      from public.claim_approval_notification_deliveries(10)
     where kind = 'member-request'
       and click_id = v_click
     limit 1;

    assert v_delivery is not null,
        'CASE E FAILED: claim did not return a member-request delivery';

    perform public.mark_approval_notification_delivery(v_delivery, 'sent', null);

    select count(*) into v_count
      from public.approval_notification_delivery
     where id = v_delivery
       and state = 'sent'
       and sent_at is not null;

    assert v_count = 1,
        'CASE F FAILED: sent delivery was not marked sent';

    select count(*) into v_count
      from pg_policies
     where schemaname = 'public'
       and tablename = 'approval_notification_delivery';

    assert v_count = 0,
        'CASE G FAILED: approval_notification_delivery should stay deny-all RLS (no policies)';

    raise notice 'PASS 0063: approval notification enqueue/claim assertions passed';
end $$;

rollback;
