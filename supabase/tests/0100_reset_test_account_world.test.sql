-- 0100_reset_test_account_world.test.sql
--
-- Transactional contract test for the A-B rig reset primitive. Canonical function:
-- supabase/schema/functions/reset_test_account_world.sql; DDL: supabase/migrations/0100_test_rig_account_flag.sql.
--
-- PINS DOWN TWO THINGS:
--   (A) The HARD BOUNDARY: reset_test_account_world RAISES for an account whose is_test_rig is not
--       TRUE, and touches nothing.
--   (B) The ORCHESTRATION: for a flagged account it deletes each guarded person (delete_person),
--       deletes each admin'd Click (delete_click), and LEAVES each non-admin Click (leave_click),
--       and is idempotent on a second run.
--
-- Run from the REPOSITORY ROOT against a throwaway/local database with migrations applied:
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0100_reset_test_account_world.test.sql
--
-- TEST-RIG CHOICES (mirroring 0094's test): the migration + canonical function are applied INSIDE
-- this transaction (both idempotent) so the test asserts the canonical text; the closing ROLLBACK
-- restores prior state. The flag is set DIRECTLY on the account (not via the <A_EMAIL>/<B_EMAIL>
-- email backfill) so the RPC's gate is exercised in isolation from the placeholder emails.

begin;

\i supabase/migrations/0100_test_rig_account_flag.sql
\i supabase/schema/functions/reset_test_account_world.sql

do $$
declare
    v_flagged      uuid := gen_random_uuid();
    v_unflagged    uuid := gen_random_uuid();
    v_person       uuid := gen_random_uuid();
    v_click_admin  uuid := gen_random_uuid();   -- the flagged account ADMINS this Click
    v_click_member uuid := gen_random_uuid();   -- the flagged account is a NON-admin member here
    v_rows         integer;
    v_state        public.membership_state;
    v_raised       boolean := false;
    v_msg          text;
begin
    -- Both accounts are real principals (account.id FK -> auth.users, 0012). Flag ONE directly.
    insert into auth.users (id, email) values
        (v_flagged,   'ab-flagged@test.local'),
        (v_unflagged, 'ab-unflagged@test.local');
    insert into public.account (id, auth_ref) values
        (v_flagged,   'ab-flagged@test.local'),
        (v_unflagged, 'ab-unflagged@test.local');
    update public.account set is_test_rig = true where id = v_flagged;

    -- The flagged account's WORLD: a guarded person, a Click it admins, a Click it merely joined.
    insert into public.person (id, display_name) values (v_person, 'AB Person P');
    insert into public.guardianship (account_id, person_id, role)
        values (v_flagged, v_person, 'primary');

    insert into public.click (id, name, category) values
        (v_click_admin,  'AB Admin Click',  'family'),
        (v_click_member, 'AB Member Click', 'family');
    insert into public.membership (account_id, click_id, can_capture, is_admin, state) values
        (v_flagged, v_click_admin,  true,  true,  'active'),   -- admin of this Click
        (v_flagged, v_click_member, false, false, 'active');   -- plain member of this Click

    -- =====================================================================
    -- (A) REFUSE an unflagged account, and touch NOTHING.
    -- =====================================================================
    begin
        perform public.reset_test_account_world(v_unflagged);
    exception when others then
        v_raised := true;
        v_msg := sqlerrm;
    end;
    assert v_raised,
        '0100 FAILED: reset_test_account_world did NOT raise for an unflagged (is_test_rig=false) '
        'account — the destructive reset must refuse any non-test account';
    assert v_msg like '%not a test-rig account%',
        '0100 FAILED: reset raised but not with the expected refusal message; got: ' || coalesce(v_msg, '<null>');
    select count(*) into v_rows from public.person where id = v_person;
    assert v_rows = 1,
        '0100 FAILED: a refused reset must not delete anything (the flagged account''s person vanished)';

    -- =====================================================================
    -- (B) RESET the flagged account: its whole world is torn down.
    -- =====================================================================
    perform public.reset_test_account_world(v_flagged);

    -- (B1) The guarded person is PURGED (delete_person); person + guardianship gone.
    select count(*) into v_rows from public.person where id = v_person;
    assert v_rows = 0,
        '0100 FAILED: the guarded person survived reset — delete_person was not orchestrated';
    select count(*) into v_rows from public.guardianship where account_id = v_flagged;
    assert v_rows = 0,
        '0100 FAILED: the guardianship survived reset — the person purge is incomplete';

    -- (B2) The admin'd Click is DELETED (delete_click); its membership cascaded away.
    select count(*) into v_rows from public.click where id = v_click_admin;
    assert v_rows = 0,
        '0100 FAILED: the admin''d Click survived reset — delete_click was not orchestrated';
    select count(*) into v_rows from public.membership where click_id = v_click_admin;
    assert v_rows = 0,
        '0100 FAILED: the admin''d Click''s membership was not cascaded by delete_click';

    -- (B3) The Click the account merely JOINED is LEFT, not deleted; membership state 'left'.
    select count(*) into v_rows from public.click where id = v_click_member;
    assert v_rows = 1,
        '0100 FAILED: reset deleted a Click the account did not admin — it must only LEAVE it';
    select m.state into v_state
      from public.membership m
     where m.account_id = v_flagged and m.click_id = v_click_member;
    assert v_state = 'left',
        '0100 FAILED: the non-admin membership was not left (state=' || coalesce(v_state::text, '<null>')
        || ') — leave_click was not orchestrated';

    -- (B4) IDEMPOTENT: a second reset of the now-empty flagged account is a no-op success (no raise).
    perform public.reset_test_account_world(v_flagged);

    raise notice 'PASS 0100: reset_test_account_world refuses unflagged, tears down the flagged '
                 'account''s world (delete_person + delete_click + leave_click), and is idempotent';
end $$;

rollback;
