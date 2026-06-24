-- 0041_group_key_wraps_and_rotation.test.sql
--
-- Phase-1 privacy-contract coverage for issue #375 — the group-key access +
-- rotation guards in migrations 0009 (fetch_my_group_key_wraps, distribute_group_key)
-- and 0031/0033 (rotate_group_key). NOT a migration. Run against a throwaway
-- Supabase BRANCH after 0001-0034 are applied. Single transaction, ROLLBACK at end.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0041_group_key_wraps_and_rotation.test.sql
--
-- The contract under test (data-model.md §7.7, PROTOCOL.md §6.5):
--   A. fetch_my_group_key_wraps is MEMBERSHIP-gated. A NON-MEMBER caller RAISES.
--   B. A member receives ONLY THEIR OWN wraps — never another member's wrapped
--      group key (the wrap is the thing only that account's Enclave can unwrap;
--      handing it to anyone else widens the surface).
--   C. rotate_group_key is ADMIN-gated. A NON-ADMIN member caller RAISES.
--   D. FORWARD REVOCATION: after a rotation whose member_wraps OMIT a removed
--      account, that account has NO group_key_wrap row at the new version, so
--      fetch_my_group_key_wraps returns nothing for it. Future content sealed
--      under the new version is unreadable to the removed member.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin    uuid := gen_random_uuid();   -- creator/admin
    v_member   uuid := gen_random_uuid();   -- an admitted ordinary member (stays)
    v_removed  uuid := gen_random_uuid();   -- an admitted member who is then removed
    v_stranger uuid := gen_random_uuid();   -- never a member
    v_click    uuid;
    v_invite   text;
    v_gkv1     uuid;
    v_err      text;
    v_count    int;
begin
    -- ---- Seed four principals ----
    insert into auth.users (id, email) values
        (v_admin,    'admin@test.local'),
        (v_member,   'member@test.local'),
        (v_removed,  'removed@test.local'),
        (v_stranger, 'stranger@test.local');

    perform pg_temp.become(v_admin);    perform public.create_account('admin@test.local');
    perform pg_temp.become(v_member);   perform public.create_account('member@test.local');
    perform pg_temp.become(v_removed);  perform public.create_account('removed@test.local');
    perform pg_temp.become(v_stranger); perform public.create_account('stranger@test.local');

    -- Admin creates a peer Click and admits the two members via the real flow.
    perform pg_temp.become(v_admin);
    v_click := public.create_click(encode('sealed-name'::bytea, 'base64'), 'peer');
    select id into v_gkv1 from public.group_key_version where click_id = v_click and version = 1;

    v_invite := public.create_invite(v_click);

    perform pg_temp.become(v_member);  perform public.join_click(v_invite);
    perform pg_temp.become(v_removed); perform public.join_click(v_invite);

    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member);
    perform public.admit_member(v_click, v_removed);

    -- Distribute the v1 group key to all three members (each gets THEIR OWN wrap).
    perform public.distribute_group_key(v_click, 1, jsonb_build_array(
        jsonb_build_object('account_id', v_admin::text,   'wrapped_group_key', encode('wrap-admin'::bytea,   'base64')),
        jsonb_build_object('account_id', v_member::text,  'wrapped_group_key', encode('wrap-member'::bytea,  'base64')),
        jsonb_build_object('account_id', v_removed::text, 'wrapped_group_key', encode('wrap-removed'::bytea, 'base64'))
    ));

    -- =====================================================================
    -- CASE A — a NON-MEMBER cannot fetch group-key wraps (raises).
    -- =====================================================================
    perform pg_temp.become(v_stranger);
    begin
        perform public.fetch_my_group_key_wraps(v_click);
        raise exception 'CASE A FAILED: a non-member fetched group-key wraps';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%caller is not a member%',
                'CASE A: expected the not-a-member error, got: ' || v_err;
    end;
    raise notice 'CASE A passed: fetch_my_group_key_wraps is membership-gated.';

    -- =====================================================================
    -- CASE B — a member receives ONLY their own wraps, never another member's.
    -- =====================================================================
    perform pg_temp.become(v_member);
    select count(*) into v_count from public.fetch_my_group_key_wraps(v_click);
    assert v_count = 1, 'CASE B: the member should see exactly one wrap (their own), got ' || v_count;

    -- The returned wrap MUST be the member's own (decodes to 'wrap-member'),
    -- proving the RPC filtered by account_id rather than returning the whole set.
    select count(*) into v_count
      from public.fetch_my_group_key_wraps(v_click) w
     where convert_from(decode(w.wrapped_group_key, 'base64'), 'UTF8') = 'wrap-member';
    assert v_count = 1, 'CASE B: the returned wrap must be the caller''s own (wrap-member)';

    -- And it must NOT contain anyone else's wrap.
    select count(*) into v_count
      from public.fetch_my_group_key_wraps(v_click) w
     where convert_from(decode(w.wrapped_group_key, 'base64'), 'UTF8') in ('wrap-admin', 'wrap-removed');
    assert v_count = 0, 'CASE B: the caller must NOT receive another member''s wrap';
    raise notice 'CASE B passed: a member gets only their own group-key wrap.';

    -- =====================================================================
    -- CASE C — a NON-ADMIN member cannot rotate the group key (raises).
    -- =====================================================================
    perform pg_temp.become(v_member);
    begin
        perform public.rotate_group_key(v_click, 1, 2, jsonb_build_array(
            jsonb_build_object('account_id', v_member::text, 'wrapped_group_key', encode('x'::bytea, 'base64'))
        ));
        raise exception 'CASE C FAILED: a non-admin rotated the group key';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%caller is not an admin%',
                'CASE C: expected the not-an-admin error, got: ' || v_err;
    end;
    raise notice 'CASE C passed: rotate_group_key is admin-gated.';

    -- =====================================================================
    -- CASE D — FORWARD REVOCATION. Admin removes v_removed, then rotates to v2
    -- with member_wraps that OMIT the removed account. The removed account must
    -- have NO wrap at the new version.
    -- =====================================================================
    perform pg_temp.become(v_admin);
    perform public.remove_member(v_click, v_removed);

    -- Rotate to version 2 — wraps for the surviving members only (admin + member).
    perform public.rotate_group_key(v_click, 1, 2, jsonb_build_array(
        jsonb_build_object('account_id', v_admin::text,  'wrapped_group_key', encode('wrap2-admin'::bytea,  'base64')),
        jsonb_build_object('account_id', v_member::text, 'wrapped_group_key', encode('wrap2-member'::bytea, 'base64'))
    ));

    -- The removed account has NO group_key_wrap row at the NEW version (v2).
    select count(*) into v_count
      from public.group_key_wrap gkw
      join public.group_key_version gkv on gkv.id = gkw.group_key_version_id
     where gkv.click_id = v_click and gkv.version = 2 and gkw.account_id = v_removed;
    assert v_count = 0, 'CASE D: the removed account must have NO wrap at the new (post-rotation) version';

    -- A surviving member DOES have a wrap at v2.
    select count(*) into v_count
      from public.group_key_wrap gkw
      join public.group_key_version gkv on gkv.id = gkw.group_key_version_id
     where gkv.click_id = v_click and gkv.version = 2 and gkw.account_id = v_member;
    assert v_count = 1, 'CASE D: a surviving member must hold a wrap at the new version';
    raise notice 'CASE D passed: forward revocation — the removed member has no key at the new version.';

    raise notice 'ALL CASES PASSED (0009 wraps own-only + 0031/0033 rotation admin-gate + forward revocation).';
end$$;

rollback;
