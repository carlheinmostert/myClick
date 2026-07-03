-- 0062_push_token_foundation.test.sql
--
-- Transactional contract test for APNs token storage. Run against a throwaway
-- Supabase branch database after migrations through 0062 are applied:
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0062_push_token_foundation.test.sql

begin;

do $$
declare
    v_account uuid := gen_random_uuid();
    v_first uuid;
    v_second uuid;
    v_count integer;
begin
    insert into auth.users (id, email) values (v_account, 'push-token@test.local');
    insert into public.account (id, auth_ref) values (v_account, 'push-token@test.local');

    perform set_config('request.jwt.claim.sub', v_account::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_account::text)::text, true);

    v_first := public.upsert_push_token('001122aabbcc', 'sandbox', 'camera.myclick.ios.dev');
    v_second := public.upsert_push_token('001122aabbcc', 'sandbox', 'camera.myclick.ios.dev');

    if v_first is distinct from v_second then
        raise exception 'FAIL A: upsert returned different ids for same APNs token';
    end if;

    select count(*) into v_count
    from public.push_token
    where account_id = v_account
      and token_hex = '001122aabbcc'
      and environment = 'sandbox'
      and bundle_id = 'camera.myclick.ios.dev';

    if v_count <> 1 then
        raise exception 'FAIL B: expected one stored push token row, found %', v_count;
    end if;

    begin
        perform public.upsert_push_token('001122aabbcc', 'preview', 'camera.myclick.ios.dev');
        raise exception 'FAIL C: unsupported APNs environment was accepted';
    exception
        when others then
            if sqlerrm = 'FAIL C: unsupported APNs environment was accepted' then
                raise;
            end if;
    end;

    raise notice 'PASS 0062: push token upsert assertions passed';
end $$;

rollback;
