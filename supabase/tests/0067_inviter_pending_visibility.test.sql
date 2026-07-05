-- 0067_inviter_pending_visibility.test.sql
--
-- Invite creators (non-admin) can read pending joins they sourced; backfill matches redeemed invites.
-- Run after migrations through 0067:
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0067_inviter_pending_visibility.test.sql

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
        (v_admin,   '0067-admin@test.local'),
        (v_inviter, '0067-inviter@test.local'),
        (v_joiner,  '0067-joiner@test.local');

    insert into public.account (id, auth_ref) values
        (v_admin,   '0067-admin@test.local'),
        (v_inviter, '0067-inviter@test.local'),
        (v_joiner,  '0067-joiner@test.local');

    insert into public.click (id, name, category)
    values (v_click, 'Click', 'peer');

    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values
        (v_admin,   v_click, true, true,  'active'),
        (v_inviter, v_click, false, false, 'active');

    perform pg_temp.become(v_inviter);
    v_invite := public.create_invite(v_click);

    perform pg_temp.become(v_joiner);
    v_membership := public.join_click(v_invite);

    -- CASE A: non-admin inviter can list the pending join they sourced.
    perform pg_temp.become(v_inviter);

    select count(*) into v_count
      from public.list_pending_members(v_click);

    assert v_count = 1,
        'CASE A FAILED: inviter expected one pending row, found ' || v_count;

    -- CASE B: my_actionable_counts includes inviter pending admits.
    select coalesce(sum(pending_admits), 0) into v_count
      from public.my_actionable_counts()
     where click_id = v_click;

    assert v_count = 1,
        'CASE B FAILED: inviter expected pending_admits=1, found ' || v_count;

    -- CASE C: backfill after invite redemption (revoke live invite; used_count remains > 0).
    delete from public.approval_notification_delivery
     where target_account_id = v_inviter;

    update public.invite
       set revoked_at = now()
     where id = v_invite::uuid;

    perform public.upsert_push_token('aabb001122cc', 'sandbox', 'camera.myclick.ios.dev');

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_inviter
       and kind = 'member-request'
       and click_id = v_click
       and request_id = v_membership
       and state = 'pending';

    assert v_count = 1,
        'CASE C FAILED: backfill did not match redeemed invite, found ' || v_count;

    raise notice 'PASS 0067: inviter pending visibility assertions passed';
end $$;

rollback;
