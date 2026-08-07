-- 0026_capture_eligibility_by_acl.test.sql
--
-- Migration 0026 (capture_eligibility_by_acl) decouples capture ELIGIBILITY (the Click's ACL
-- shape) from the deferred capture LICENCE (billing). can_capture now follows the Click's
-- category — see docs/adr/0012 and data-model.md §6.1 / §7.4. This suite is the missing guard
-- for that load-bearing correctness rule (recognition is the premises-scoped UNION of every
-- Click the photographer can_capture; a false flag silently darkens recognition).
--
-- Asserted contract:
--   * create_click  -> the CREATOR is capture-eligible (can_capture = true) under their own
--                      Click for family, peer AND school (the creator is always owner/admin).
--   * admit_member  -> an admitted member of a PEER   Click (symmetric) can_capture = true.
--   * admit_member  -> an admitted member of a FAMILY Click (symmetric) can_capture = true.
--   * admit_member  -> an admitted member of a SCHOOL Click (asymmetric) can_capture = FALSE
--                      (still an ACTIVE member — capture is granted later via propose/accept).
--
-- Run against a throwaway Supabase branch (or the local stack) AFTER 0001-0026 are applied. It
-- needs the real auth.users table + auth.uid(). Single transaction, ROLLBACK.
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0026_capture_eligibility_by_acl.test.sql

begin;

-- Drive auth.uid() to an arbitrary principal (matches the 0061 fixture helper).
create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

-- Read one membership's capture-eligibility flag. Returns NULL when no such membership row
-- exists, so `is true` / `is false` assertions fail loudly on a missing membership.
create or replace function pg_temp.can_capture(p_click uuid, p_account uuid) returns boolean
language sql as $$
    select m.can_capture
      from public.membership m
     where m.click_id = p_click
       and m.account_id = p_account;
$$;

do $$
declare
    v_founder       uuid := gen_random_uuid();
    v_peer_member   uuid := gen_random_uuid();
    v_family_member uuid := gen_random_uuid();
    v_school_member uuid := gen_random_uuid();
    v_peer_click    uuid;
    v_family_click  uuid;
    v_school_click  uuid;
    v_invite        text;
begin
    -- Seed the auth principals and their accounts (account.id := auth.uid(), so the account id
    -- IS the auth-user id and membership.account_id keys on it directly — migration 0006/0018).
    insert into auth.users (id, email) values
        (v_founder,       'founder@test.local'),
        (v_peer_member,   'peer-member@test.local'),
        (v_family_member, 'family-member@test.local'),
        (v_school_member, 'school-member@test.local');

    perform pg_temp.become(v_founder);       perform public.create_account('founder@test.local');
    perform pg_temp.become(v_peer_member);   perform public.create_account('peer-member@test.local');
    perform pg_temp.become(v_family_member); perform public.create_account('family-member@test.local');
    perform pg_temp.become(v_school_member); perform public.create_account('school-member@test.local');

    -- The founder mints one Click of each category (name arrives as base64 ciphertext).
    perform pg_temp.become(v_founder);
    v_peer_click   := public.create_click(encode('sealed-peer'::bytea,   'base64'), 'peer');
    v_family_click := public.create_click(encode('sealed-family'::bytea, 'base64'), 'family');
    v_school_click := public.create_click(encode('sealed-school'::bytea, 'base64'), 'school');

    -- ---------------------------------------------------------------------------------------
    -- CASE 1 — create_click: the CREATOR is capture-eligible under their own Click for EVERY
    -- category (owner/admin is always a capturer, whatever the ACL shape).
    -- ---------------------------------------------------------------------------------------
    assert pg_temp.can_capture(v_peer_click, v_founder) is true,
        'CASE 1a FAILED: creator can_capture must be true for a PEER Click';
    assert pg_temp.can_capture(v_family_click, v_founder) is true,
        'CASE 1b FAILED: creator can_capture must be true for a FAMILY Click';
    assert pg_temp.can_capture(v_school_click, v_founder) is true,
        'CASE 1c FAILED: creator can_capture must be true for a SCHOOL Click';

    -- ---------------------------------------------------------------------------------------
    -- CASE 2 — admit_member on a PEER (symmetric) Click: admitted member can_capture = true.
    -- Flow: founder mints an invite; member joins (state -> pending); founder admits.
    -- ---------------------------------------------------------------------------------------
    perform pg_temp.become(v_founder);
    v_invite := public.create_invite(v_peer_click);
    perform pg_temp.become(v_peer_member);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_founder);
    perform public.admit_member(v_peer_click, v_peer_member);

    assert pg_temp.can_capture(v_peer_click, v_peer_member) is true,
        'CASE 2 FAILED: an admitted PEER member must be capture-eligible (can_capture = true)';

    -- ---------------------------------------------------------------------------------------
    -- CASE 3 — admit_member on a FAMILY (symmetric) Click: admitted member can_capture = true.
    -- ---------------------------------------------------------------------------------------
    perform pg_temp.become(v_founder);
    v_invite := public.create_invite(v_family_click);
    perform pg_temp.become(v_family_member);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_founder);
    perform public.admit_member(v_family_click, v_family_member);

    assert pg_temp.can_capture(v_family_click, v_family_member) is true,
        'CASE 3 FAILED: an admitted FAMILY member must be capture-eligible (can_capture = true)';

    -- ---------------------------------------------------------------------------------------
    -- CASE 4 — admit_member on a SCHOOL (asymmetric) Click: admitted member can_capture = FALSE.
    -- The member IS admitted (state = active) but is NOT yet a capturer; capture is granted
    -- later via the two-sided propose/accept flow (out of scope for admission).
    -- ---------------------------------------------------------------------------------------
    perform pg_temp.become(v_founder);
    v_invite := public.create_invite(v_school_click);
    perform pg_temp.become(v_school_member);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_founder);
    perform public.admit_member(v_school_click, v_school_member);

    assert pg_temp.can_capture(v_school_click, v_school_member) is false,
        'CASE 4 FAILED: an admitted SCHOOL member must NOT be capture-eligible (can_capture = false)';

    -- Guard: prove CASE 4's false is a real admitted membership, not a missing row. The school
    -- member must be an ACTIVE member (admission happened) who simply is not a capturer yet.
    assert exists (
        select 1 from public.membership m
         where m.click_id = v_school_click
           and m.account_id = v_school_member
           and m.state = 'active'
    ), 'CASE 4 GUARD FAILED: the SCHOOL member should be an ACTIVE member (just not a capturer)';

    raise notice '0026 capture-eligibility ACL: all cases passed (creator/family/peer/school + admit peer/family/school)';
end;
$$;

rollback;
