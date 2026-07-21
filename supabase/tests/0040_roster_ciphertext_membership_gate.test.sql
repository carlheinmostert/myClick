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
--   B. A member gets ONLY state='approved' opt-in people. A person the ADMIN has
--      REMOVED from the Click (opt-in 'rejected') is ABSENT from the roster
--      ciphertext — the camera never sees a face the roster owner said no to.
--
-- WHY CASE B TESTS ADMIN-REMOVAL AND NOT 'pending' (contract change, 2026-06-27):
--   CASE B used to seed a 'pending' opt-in and assert it was excluded. That is no
--   longer a reachable state on this path. ADR-0018 ("Guardian opt-in is immediate;
--   admin curates by removal", implemented in migration
--   0053_immediate_optin_admin_remove.sql) changed the consent contract: a guardian
--   opting in their OWN child is IMMEDIATE and authoritative, so opt_in_person now
--   mints state='approved' directly — there is no admin pre-approval step and no
--   'pending' opt-in for it to leave behind. The admin's lever moved from
--   GATEKEEPING to CURATION-BY-REMOVAL (admin_remove_person, which stamps the
--   opt-in 'rejected').
--
--   So the load-bearing exclusion MOVED. What must never leak into the roster today
--   is not an un-approved face but an ADMIN-REMOVED one. CASE B asserts that, and
--   asserts the two properties that make the removal meaningful: the person WAS in
--   the roster before the removal (so the exclusion is caused by the removal, not by
--   the fixture never getting them in), and a guardian CANNOT silently re-add a child
--   an admin removed. Testing 'pending' here would assert nothing — it would seed an
--   unreachable state and pass vacuously.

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
    v_person_ok uuid := gen_random_uuid();   -- opted in, left alone      -> in the roster
    v_person_rm uuid := gen_random_uuid();   -- opted in, ADMIN-REMOVED   -> NOT in the roster
    v_optin_ok  uuid;
    v_optin_rm  uuid;
    v_err       text;
    v_count     int;
    v_state     public.optin_state;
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
    perform public.create_person(v_person_rm, encode('sealed-name-rm'::bytea, 'base64'), false, null);

    -- Each gets one stored embedding template + a group-key content-key wrap, so
    -- a roster row could be assembled IF the opt-in is approved. store_embedding
    -- takes the ciphertext as BASE64 TEXT (decoded in-SQL) after migration 0015.
    perform public.store_embedding(v_person_ok, 0::smallint, encode('emb-ok'::bytea, 'base64'), 'mfn-v1');
    perform public.store_embedding(v_person_rm, 0::smallint, encode('emb-rm'::bytea, 'base64'), 'mfn-v1');

    perform public.put_content_key_wraps(v_person_ok, jsonb_build_array(jsonb_build_object(
        'wrapped_under', 'group_key',
        'group_key_version_id', v_gkv1::text,
        'wrapped_content_key', encode('ck-ok'::bytea, 'base64'))));
    perform public.put_content_key_wraps(v_person_rm, jsonb_build_array(jsonb_build_object(
        'wrapped_under', 'group_key',
        'group_key_version_id', v_gkv1::text,
        'wrapped_content_key', encode('ck-rm'::bytea, 'base64'))));

    -- Opt both into the Click. Under ADR-0018 / migration 0053 this is IMMEDIATE:
    -- opt_in_person mints state='approved' on the spot, so both people are in the
    -- roster from here. There is no approve_optin call — it is vestigial on this path
    -- (its admin gate is still covered, in 0042 CASE A) and would be a no-op against
    -- an already-'approved' row.
    -- consent_ref MUST be NULL (migration 0025 rejects free-text consent PII).
    v_optin_ok := public.opt_in_person(v_click, v_person_ok, null);
    v_optin_rm := public.opt_in_person(v_click, v_person_rm, null);

    -- The immediate-opt-in contract itself, asserted rather than assumed: if a future
    -- change reverts opt_in_person to minting 'pending', this fails loudly HERE
    -- instead of quietly making CASE B's exclusion vacuous.
    select state into v_state from public.optin where id = v_optin_ok;
    assert v_state = 'approved',
        'FIXTURE (ADR-0018): opt_in_person must mint state=approved immediately, got: ' || v_state;
    select state into v_state from public.optin where id = v_optin_rm;
    assert v_state = 'approved',
        'FIXTURE (ADR-0018): opt_in_person must mint state=approved immediately, got: ' || v_state;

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
    -- CASE B — a member gets ONLY people still on the roster. An ADMIN-REMOVED
    -- person is absent, the removal stands, and a guardian cannot undo it.
    -- (ADR-0018 / migration 0053 — see the header for why this replaced 'pending'.)
    -- =====================================================================
    perform pg_temp.become(v_admin);

    -- B0 (PRECONDITION, not decoration) — BOTH people are in the roster BEFORE the
    -- removal. This is what makes the B2 exclusion mean something: it proves the
    -- absence below is caused by admin_remove_person, and not by a fixture that never
    -- got the person into the roster in the first place.
    select count(*) into v_count
      from public.fetch_roster_ciphertext(v_click) r
     where r.person_id = v_person_ok;
    assert v_count >= 1, 'CASE B0: the opted-in person must appear in the roster ciphertext';

    select count(*) into v_count
      from public.fetch_roster_ciphertext(v_click) r
     where r.person_id = v_person_rm;
    assert v_count >= 1,
        'CASE B0: the to-be-removed person must be IN the roster before the admin removes them';

    -- The admin curates the roster by REMOVAL (the ADR-0018 lever).
    perform public.admin_remove_person(v_click, v_person_rm);

    -- B1 — the removal is recorded as the roster owner's no.
    select state into v_state from public.optin where id = v_optin_rm;
    assert v_state = 'rejected',
        'CASE B1: admin_remove_person must stamp the opt-in rejected, got: ' || v_state;

    -- B2 — THE PRIVACY LINE: the admin-removed person is ABSENT from the roster
    -- ciphertext. The camera never ships a face the Click's admin took off the roster.
    select count(*) into v_count
      from public.fetch_roster_ciphertext(v_click) r
     where r.person_id = v_person_rm;
    assert v_count = 0,
        'CASE B2: the ADMIN-REMOVED person must NOT appear in the roster ciphertext';

    -- B3 — the person who was NOT removed is untouched. Removal is surgical; it does
    -- not collaterally empty the roster (which would make B2 pass for the wrong reason).
    select count(*) into v_count
      from public.fetch_roster_ciphertext(v_click) r
     where r.person_id = v_person_ok;
    assert v_count >= 1,
        'CASE B3: the person who was not removed must REMAIN in the roster ciphertext';

    -- B4 — THE REMOVAL STANDS. A guardian cannot silently re-add a child an admin
    -- removed; opt_in_person fails loud on a 'rejected' row (migration 0053). Without
    -- this, B2 would only prove a removal that any guardian could immediately undo.
    begin
        v_optin_rm := public.opt_in_person(v_click, v_person_rm, null);
        raise exception 'CASE B4 FAILED: a guardian silently re-added an admin-removed person';
    exception
        when others then
            v_err := sqlerrm;
            assert v_err like '%removed from this Click by an admin%',
                'CASE B4: expected the admin-removal-stands error, got: ' || v_err;
    end;

    -- ...and the re-add attempt left the roster exactly as the admin set it.
    select count(*) into v_count
      from public.fetch_roster_ciphertext(v_click) r
     where r.person_id = v_person_rm;
    assert v_count = 0,
        'CASE B4: a rejected re-add must leave the removed person OUT of the roster ciphertext';

    raise notice 'CASE B passed: admin-removed people are excluded from the roster ciphertext, the removal is stamped rejected, untouched people remain, and a guardian cannot re-add.';

    raise notice 'ALL CASES PASSED (0009 fetch_roster_ciphertext membership-gate + ADR-0018 admin-removal exclusion).';
end$$;

rollback;
