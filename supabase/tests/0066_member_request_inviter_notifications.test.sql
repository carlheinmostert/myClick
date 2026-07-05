-- 0066_member_request_inviter_notifications.test.sql
--
-- Inviter (non-admin) member-request APNs + token-registration backfill.
-- Run after migrations through 0066:
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0066_member_request_inviter_notifications.test.sql

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin       uuid := gen_random_uuid();
    v_inviter     uuid := gen_random_uuid();
    v_joiner      uuid := gen_random_uuid();
    v_click       uuid := gen_random_uuid();
    v_invite      text;
    v_membership  uuid;
    v_count       integer;
begin
    insert into auth.users (id, email) values
        (v_admin,   'inviter-admin@test.local'),
        (v_inviter, 'inviter-member@test.local'),
        (v_joiner,  'inviter-joiner@test.local');

    insert into public.account (id, auth_ref) values
        (v_admin,   'inviter-admin@test.local'),
        (v_inviter, 'inviter-member@test.local'),
        (v_joiner,  'inviter-joiner@test.local');

    insert into public.click (id, name, category)
    values (v_click, 'Click', 'peer');

    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values
        (v_admin,   v_click, true, true,  'active'),
        (v_inviter, v_click, false, false, 'active');

    perform pg_temp.become(v_inviter);
    perform public.upsert_push_token('001122aabbcc', 'sandbox', 'camera.myclick.ios.dev');
    v_invite := public.create_invite(v_click);

    -- CASE A: non-admin inviter receives member-request when invitee joins.
    perform pg_temp.become(v_joiner);
    v_membership := public.join_click(v_invite);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_inviter
       and kind = 'member-request'
       and click_id = v_click
       and request_id = v_membership
       and state = 'pending';

    assert v_count = 1,
        'CASE A FAILED: expected one pending member-request delivery for non-admin inviter, found ' || v_count;

    -- CASE B: token registration after join backfills the inviter queue.
    delete from public.approval_notification_delivery
     where target_account_id = v_inviter;

    perform pg_temp.become(v_inviter);
    perform public.upsert_push_token('001122aabbcc', 'sandbox', 'camera.myclick.ios.dev');

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_inviter
       and kind = 'member-request'
       and click_id = v_click
       and request_id = v_membership
       and state = 'pending';

    assert v_count = 1,
        'CASE B FAILED: upsert_push_token did not backfill inviter member-request delivery, found ' || v_count;

    raise notice 'PASS 0066: inviter member-request notification assertions passed';
end $$;

rollback;
