-- 0040_roster_ciphertext_membership_gate.test.sql
--
-- Phase-1 privacy-contract coverage for issue #375 — the roster-read guard in
-- migration 0009 (Family 6, key distribution). NOT a migration (it lives outside
-- supabase/migrations/, so it never auto-applies). Run it against a throwaway
-- Supabase BRANCH database AFTER 0001-0034 are applied (it needs the real
-- auth.users table + auth.uid() claim resolution that 0012 wires). Everything
-- runs inside a single transaction that ROLLS BACK at the end, so it leaves no
-- residue.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0040_roster_ciphertext_membership_gate.test.sql
--
-- It drives auth.uid() the same way GoTrue does: by setting the JWT `sub` claim
-- on the session (set_config('request.jwt.claim.sub', <uuid>, true)). The
-- pg_temp.become() helper flips the "current caller" between principals.
--
-- The contract under test (data-model.md §7.7 / §8.3.1, migration 0009):
--   A. fetch_roster_ciphertext is MEMBERSHIP-gated. A NON-MEMBER caller RAISES
--      'caller is not a member' and reads nothing.
--   B. A member gets ONLY state='approved' opt-in people. A person whose opt-in
--      is 'pending' (or 'rejected') is ABSENT from the roster ciphertext — the
--      camera never sees an un-approved face.

begin;

-- Local helper: become a given principal for subsequent RPC calls.
create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin     uuid := gen_random_uuid();  -- creator/admin of the Click (a member)
    v_stranger  uuid := gen_random_uuid();  -- never a member of the Click
    v_click     uuid;
    v_gkv1      uuid;                        -- group-key version 1 (minted by create_click)
    v_person_ok uuid := gen_random_uuid();   -- opted in AND approved -> in the roster
    v_person_pd uuid := gen_random_uuid();   -- opted in but PENDING   -> NOT in the roster
    v_optin_ok  uuid;
    v_optin_pd  uuid;
    v_err       text;
    v_count     int;
begin
    -- ---- Seed two real principals (auth.users + account, FK-satisfied) ----
    insert into auth.users (id, email) values
        (v_admin,    'admin@test.local'),
        (v_stranger, 'stranger@test.local');

    perform pg_temp.become(v_admin);
    perform public.create_account('admin@test.local');
    perform pg_temp.become(v_stranger);
    perform public.create_account('stranger@test.local');

    -- Admin creates a family Click (auto: active admin membership + GroupKeyVersion 1).
    perform pg_temp.become(v_admin);
    -- create_click(name_ciphertext base64, category) after migration 0023/0026.
    v_click := public.create_click(encode('sealed-click-name'::bytea, 'base64'), 'family');

    select id into v_gkv1 from public.group_key_version
     where click_id = v_click and version = 1;

    -- Two people the admin guards. create_person(id, name_ciphertext, is_self, age_ciphertext)
    -- after migrations 0013/0020/0025.
    perform public.create_person(v_person_ok, encode('sealed-name-ok'::bytea, 'base64'), false, null);
    perform public.create_person(v_person_pd, encode('sealed-name-pd'::bytea, 'base64'), false, null);

    -- Each gets one stored embedding template + a group-key content-key wrap, so
    -- a roster row could be assembled IF the opt-in is approved. store_embedding
    -- takes the ciphertext as BASE64 TEXT (decoded in-SQL) after migration 0015.
    perform public.store_embedding(v_person_ok, 0::smallint, encode('emb-ok'::bytea, 'base64'), 'mfn-v1');
    perform public.store_embedding(v_person_pd, 0::smallint, encode('emb-pd'::bytea, 'base64'), 'mfn-v1');

    perform public.put_content_key_wraps(v_person_ok, jsonb_build_array(jsonb_build_object(
        'wrapped_under', 'group_key',
        'group_key_version_id', v_gkv1::text,
        'wrapped_content_key', encode('ck-ok'::bytea, 'base64'))));
    perform public.put_content_key_wraps(v_person_pd, jsonb_build_array(jsonb_build_object(
        'wrapped_under', 'group_key',
        'group_key_version_id', v_gkv1::text,
        'wrapped_content_key', encode('ck-pd'::bytea, 'base64'))));

    -- Opt both into the Click. _ok is approved (admin approves); _pd stays pending.
    -- consent_ref MUST be NULL (migration 0025 rejects free-text consent PII).
    v_optin_ok := public.opt_in_person(v_click, v_person_ok, null);
    v_optin_pd := public.opt_in_person(v_click, v_person_pd, null);
    perform public.approve_optin(v_optin_ok);
    -- v_optin_pd is deliberately NOT approved -> remains 'pending'.

    -- =====================================================================
    -- CASE A — a NON-MEMBER cannot read the roster ciphertext (raises).
    -- =====================================================================
    perform pg_temp.become(v_stranger);
    begin
        perform public.fetch_roster_ciphertext(v_click);
        raise exception 'CASE A FAILED: a non-member read fetch_roster_ciphertext';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%caller is not a member%',
                'CASE A: expected the not-a-member error, got: ' || v_err;
    end;
    raise notice 'CASE A passed: fetch_roster_ciphertext is membership-gated (non-member raises).';

    -- =====================================================================
    -- CASE B — a member gets ONLY the approved person; the pending person is absent.
    -- =====================================================================
    perform pg_temp.become(v_admin);

    -- The approved person IS present.
    select count(*) into v_count
      from public.fetch_roster_ciphertext(v_click) r
     where r.person_id = v_person_ok;
    assert v_count >= 1, 'CASE B: the approved person must appear in the roster ciphertext';

    -- The PENDING person is ABSENT (the privacy line: un-approved faces never ship).
    select count(*) into v_count
      from public.fetch_roster_ciphertext(v_click) r
     where r.person_id = v_person_pd;
    assert v_count = 0, 'CASE B: the pending (un-approved) person must NOT appear in the roster ciphertext';

    raise notice 'CASE B passed: only state=approved opt-ins are returned; pending is excluded.';

    raise notice 'ALL CASES PASSED (0009 fetch_roster_ciphertext membership-gate + approved-only).';
end$$;

rollback;
