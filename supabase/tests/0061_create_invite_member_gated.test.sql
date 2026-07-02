-- 0061_create_invite_member_gated.test.sql
--
-- Click Hub C7 — create_invite is is_member-gated (active membership), not is_admin-gated.
-- Run against a throwaway Supabase branch after 0061 is applied. Single transaction, ROLLBACK.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0061_create_invite_member_gated.test.sql

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_member  uuid := gen_random_uuid();
    v_click   uuid;
    v_invite  text;
    v_token   text;
begin
    insert into auth.users (id, email) values
        (v_admin,  'admin@test.local'),
        (v_member, 'member@test.local');

    perform pg_temp.become(v_admin);  perform public.create_account('admin@test.local');
    perform pg_temp.become(v_member); perform public.create_account('member@test.local');

    perform pg_temp.become(v_admin);
    v_click := public.create_click(encode('sealed-name'::bytea, 'base64'), 'peer');
    v_invite := public.create_invite(v_click);

    perform pg_temp.become(v_member);
    perform public.join_click(v_invite);

    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member);

    -- Non-admin active member may mint an invite (C7 contract).
    perform pg_temp.become(v_member);
    v_token := public.create_invite(v_click);
    assert v_token is not null and length(v_token) > 0,
        'CASE A FAILED: non-admin active member could not create_invite';

    -- Pending joiner (not yet admitted) still blocked.
    perform pg_temp.become(v_admin);
    v_invite := public.create_invite(v_click);
    declare
        v_pending uuid := gen_random_uuid();
    begin
        insert into auth.users (id, email) values (v_pending, 'pending@test.local');
        perform pg_temp.become(v_pending); perform public.create_account('pending@test.local');
        perform pg_temp.become(v_pending);
        perform public.join_click(v_invite);

        begin
            perform public.create_invite(v_click);
            raise exception 'CASE B FAILED: pending member created an invite';
        exception
            when others then
                assert sqlerrm like '%not a member%',
                    'CASE B: expected not-a-member error, got: ' || sqlerrm;
        end;
    end;
end;
$$;

rollback;
