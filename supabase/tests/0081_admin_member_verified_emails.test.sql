-- 0081_admin_member_verified_emails.test.sql
--
-- Transactional contract test for the SCHOOL-ADMIN VERIFIED-EMAIL READ (#818 / #781,
-- guardian-binding spec §5.2 / §6, ADR-0046, migration 0081).
--
-- This RPC is the POSTURE-CRACK: it is the one place in the whole surface that returns a plaintext
-- account email. Its gates are therefore not "nice to have" — they ARE the feature's licence to
-- exist. This test pins every one of them, and pins the two structural properties (SECURITY DEFINER
-- + pinned empty search_path; no anon EXECUTE) that a careless later edit could quietly drop.
--
-- Run against a throwaway Supabase branch database after migrations through 0081:
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0081_admin_member_verified_emails.test.sql
--
-- Single transaction, ROLLBACK at the end — it writes nothing durable.
--
-- The matrix under test:
--   CASE A  admin of a SCHOOL Click ....... ALLOWED (verified emails + the children each member guards)
--   CASE B  an UNVERIFIED email ........... EXCLUDED (returned NULL; the member row still lists)
--   CASE C  non-admin MEMBER .............. REFUSED
--   CASE D  NON-member ..................... REFUSED
--   CASE E  admin of a PEER Click ......... REFUSED (out of scope)
--   CASE F  admin of a FAMILY Click ....... REFUSED (out of scope)
--   CASE G  an authorized read ............ PERSISTS NOTHING (row counts unmoved)
--   CASE H  structural ..................... SECURITY DEFINER + STABLE + search_path pinned; anon has no EXECUTE

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin    uuid := gen_random_uuid();   -- admin of the school Click (and of the peer/family ones)
    v_member   uuid := gen_random_uuid();   -- plain member, VERIFIED email, guards one child here
    v_unverif  uuid := gen_random_uuid();   -- plain member, UNVERIFIED email, guards nobody
    v_outsider uuid := gen_random_uuid();   -- not a member of anything
    v_school   uuid := gen_random_uuid();
    v_peer     uuid := gen_random_uuid();
    v_family   uuid := gen_random_uuid();
    v_child_a  uuid := gen_random_uuid();   -- guarded by v_admin
    v_child_m  uuid := gen_random_uuid();   -- guarded by v_member
    v_n        integer;
    v_email    text;
    v_kids     jsonb;
    v_refused  boolean;
    v_err      text;
    v_before   bigint;
    v_after    bigint;
begin
    -- =======================================================================
    -- Fixtures. Direct inserts (the 0063-0067 test style): the test role owns the tables and
    -- bypasses RLS, which gives exact control over category / is_admin / state / email_confirmed_at.
    -- =======================================================================

    -- The email spine. VERIFIED accounts carry email_confirmed_at; v_unverif deliberately does NOT —
    -- that NULL is what CASE B proves the RPC refuses to surface.
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,    'admin@school.test',      now()),
        (v_member,   'parent@school.test',     now()),
        (v_outsider, 'outsider@school.test',   now()),
        (v_unverif,  'unverified@school.test', null);

    insert into public.account (id, auth_ref) values
        (v_admin,    'admin@school.test'),
        (v_member,   'parent@school.test'),
        (v_unverif,  'unverified@school.test'),
        (v_outsider, 'outsider@school.test');

    insert into public.click (id, name, category) values
        (v_school, 'Click', 'school'),
        (v_peer,   'Click', 'peer'),
        (v_family, 'Click', 'family');

    -- The school Click: v_admin governs; v_member + v_unverif are plain members; v_outsider is NOT in.
    insert into public.membership (account_id, click_id, can_capture, is_admin, state) values
        (v_admin,   v_school, true,  true,  'active'),
        (v_member,  v_school, false, false, 'active'),
        (v_unverif, v_school, false, false, 'active');

    -- The SAME caller also governs a PEER and a FAMILY Click. This is the sharp case: v_admin passes
    -- the admin gate on both, so only the category gate can refuse them (CASE E / CASE F).
    insert into public.membership (account_id, click_id, can_capture, is_admin, state) values
        (v_admin, v_peer,   true, true, 'active'),
        (v_admin, v_family, true, true, 'active');

    -- Two children, each guarded by a different member, both APPROVED into the school roster.
    -- display_name_ciphertext is set, so name_needs_backfill must come back false.
    insert into public.person (id, display_name, display_name_ciphertext) values
        (v_child_a, 'Person A', convert_to('sealed-child-a', 'UTF8')),
        (v_child_m, 'Person M', convert_to('sealed-child-m', 'UTF8'));

    insert into public.guardianship (account_id, person_id, role) values
        (v_admin,  v_child_a, 'primary'),
        (v_member, v_child_m, 'primary');

    insert into public.optin (person_id, click_id, state) values
        (v_child_a, v_school, 'approved'),
        (v_child_m, v_school, 'approved');

    -- =======================================================================
    -- CASE A — the admin of a SCHOOL Click gets the verified emails + guarded children.
    -- =======================================================================
    perform pg_temp.become(v_admin);

    select count(*) into v_n from public.get_click_member_verified_emails(v_school);
    assert v_n = 3,
        'CASE A FAILED: expected one row per ACTIVE member (3), got ' || v_n;

    select r.verified_email into v_email
      from public.get_click_member_verified_emails(v_school) r
     where r.account_id = v_member;
    assert v_email = 'parent@school.test',
        'CASE A FAILED: the admin did not get the member''s verified email, got: ' || coalesce(v_email, '<null>');

    -- The guarded-children half of the binding: the member's row carries exactly the child they guard.
    select r.guarded_children into v_kids
      from public.get_click_member_verified_emails(v_school) r
     where r.account_id = v_member;
    assert jsonb_array_length(v_kids) = 1,
        'CASE A FAILED: expected exactly 1 guarded child for the member, got ' || jsonb_array_length(v_kids);
    assert (v_kids -> 0 ->> 'person_id')::uuid = v_child_m,
        'CASE A FAILED: the member''s row carries the wrong child';
    assert (v_kids -> 0 ->> 'display_name_ciphertext') is not null,
        'CASE A FAILED: the child''s name ciphertext is missing (the admin cannot match without it)';
    assert (v_kids -> 0 ->> 'name_needs_backfill')::boolean = false,
        'CASE A FAILED: name_needs_backfill must be false when the name ciphertext is present';

    -- Children are attributed PER GUARDIAN, not smeared across the Click: the admin's own row carries
    -- only the admin's own child.
    select r.guarded_children into v_kids
      from public.get_click_member_verified_emails(v_school) r
     where r.account_id = v_admin;
    assert jsonb_array_length(v_kids) = 1 and (v_kids -> 0 ->> 'person_id')::uuid = v_child_a,
        'CASE A FAILED: the admin''s row must carry exactly the child the admin guards';

    -- =======================================================================
    -- CASE B — an UNVERIFIED email is EXCLUDED (NULL), and never leaks by any path.
    -- =======================================================================
    select r.verified_email into v_email
      from public.get_click_member_verified_emails(v_school) r
     where r.account_id = v_unverif;
    assert v_email is null,
        'CASE B FAILED: an UNVERIFIED email was surfaced: ' || coalesce(v_email, '<null>');

    select count(*) into v_n
      from public.get_click_member_verified_emails(v_school) r
     where r.verified_email = 'unverified@school.test';
    assert v_n = 0,
        'CASE B FAILED: the unverified address leaked into the result set';

    -- The member is still LISTED — the admin sees who is in the Click and what they guard; they just
    -- have no verified email to match on (a deliberate choice: exclude the email, not the member).
    select count(*) into v_n
      from public.get_click_member_verified_emails(v_school) r
     where r.account_id = v_unverif;
    assert v_n = 1,
        'CASE B FAILED: the unverified member must still be listed, with a NULL email';

    -- A member who guards nobody yields an EMPTY array, never a NULL (the client never nil-checks).
    select r.guarded_children into v_kids
      from public.get_click_member_verified_emails(v_school) r
     where r.account_id = v_unverif;
    assert v_kids = '[]'::jsonb,
        'CASE B FAILED: a member guarding nobody must yield an empty array, got: ' || coalesce(v_kids::text, '<null>');

    -- =======================================================================
    -- CASE C — a NON-ADMIN member is REFUSED.
    -- =======================================================================
    perform pg_temp.become(v_member);
    v_refused := false;
    begin
        perform * from public.get_click_member_verified_emails(v_school);
    exception when others then
        v_refused := true;
        v_err := sqlerrm;
    end;
    assert v_refused,
        'CASE C FAILED: a NON-ADMIN member read the members'' emails';
    assert v_err like '%not an admin%',
        'CASE C FAILED: expected a not-an-admin refusal, got: ' || v_err;

    -- =======================================================================
    -- CASE D — a NON-MEMBER is REFUSED (is_admin implies an active membership).
    -- =======================================================================
    perform pg_temp.become(v_outsider);
    v_refused := false;
    begin
        perform * from public.get_click_member_verified_emails(v_school);
    exception when others then
        v_refused := true;
        v_err := sqlerrm;
    end;
    assert v_refused,
        'CASE D FAILED: a NON-MEMBER read the members'' emails';
    assert v_err like '%not an admin%',
        'CASE D FAILED: expected a not-an-admin refusal (is_admin implies membership), got: ' || v_err;

    -- =======================================================================
    -- CASE E — an admin of a PEER Click is REFUSED. Same caller, same rights, wrong category:
    -- only the school scope keeps the crack legitimate.
    -- =======================================================================
    perform pg_temp.become(v_admin);
    v_refused := false;
    begin
        perform * from public.get_click_member_verified_emails(v_peer);
    exception when others then
        v_refused := true;
        v_err := sqlerrm;
    end;
    assert v_refused,
        'CASE E FAILED: an admin of a PEER Click read the members'' emails';
    assert v_err like '%SCHOOL Clicks only%',
        'CASE E FAILED: expected the school-scope refusal, got: ' || v_err;

    -- =======================================================================
    -- CASE F — an admin of a FAMILY Click is REFUSED. Every account is admin of its own family
    -- Click, so this is the widest possible accidental exposure; it must be shut.
    -- =======================================================================
    v_refused := false;
    begin
        perform * from public.get_click_member_verified_emails(v_family);
    exception when others then
        v_refused := true;
        v_err := sqlerrm;
    end;
    assert v_refused,
        'CASE F FAILED: an admin of a FAMILY Click read the members'' emails';
    assert v_err like '%SCHOOL Clicks only%',
        'CASE F FAILED: expected the school-scope refusal, got: ' || v_err;

    -- =======================================================================
    -- CASE G — an AUTHORIZED read PERSISTS NOTHING. "Stores nothing new" is the load-bearing half of
    -- the ADR-0046 bargain: the email is read on demand and returned, never written to the app schema.
    -- =======================================================================
    perform pg_temp.become(v_admin);

    select (select count(*) from auth.users)
         + (select count(*) from public.account)
         + (select count(*) from public.membership)
         + (select count(*) from public.click)
         + (select count(*) from public.person)
         + (select count(*) from public.guardianship)
         + (select count(*) from public.optin)
         + (select count(*) from public.content_key_wrap)
      into v_before;

    perform * from public.get_click_member_verified_emails(v_school);

    select (select count(*) from auth.users)
         + (select count(*) from public.account)
         + (select count(*) from public.membership)
         + (select count(*) from public.click)
         + (select count(*) from public.person)
         + (select count(*) from public.guardianship)
         + (select count(*) from public.optin)
         + (select count(*) from public.content_key_wrap)
      into v_after;

    assert v_before = v_after,
        'CASE G FAILED: the read wrote something — row counts moved from ' || v_before || ' to ' || v_after;

    -- =======================================================================
    -- CASE H — structural guards. A later edit that drops SECURITY DEFINER, unpins search_path,
    -- makes the function volatile (i.e. able to write), or hands EXECUTE to anon must fail here.
    -- =======================================================================
    select count(*) into v_n
      from pg_proc pr
      join pg_namespace ns on ns.oid = pr.pronamespace
     where ns.nspname = 'public'
       and pr.proname = 'get_click_member_verified_emails'
       and pr.prosecdef                       -- SECURITY DEFINER (it must read auth.users)
       and pr.provolatile = 's'               -- STABLE: a pure read, structurally unable to write
       and pr.proconfig is not null
       and exists (select 1 from unnest(pr.proconfig) cfg where cfg like 'search_path=%');
    assert v_n = 1,
        'CASE H FAILED: the function must be SECURITY DEFINER + STABLE + search_path-pinned';

    assert not has_function_privilege('anon', 'public.get_click_member_verified_emails(uuid)', 'execute'),
        'CASE H FAILED: anon must never hold EXECUTE on the verified-email read';
    assert has_function_privilege('authenticated', 'public.get_click_member_verified_emails(uuid)', 'execute'),
        'CASE H FAILED: authenticated must hold EXECUTE (the admin''s device calls it; the body does the gating)';
end;
$$;

rollback;
