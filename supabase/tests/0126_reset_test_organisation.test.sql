-- 0126_reset_test_organisation.test.sql
--
-- Transactional contract for the A19 portal E2E reset primitive.
-- Canonical: supabase/schema/functions/reset_test_organisation.sql
--            supabase/schema/functions/mark_test_organisation.sql
-- DDL:       supabase/migrations/0126_organisation_test_rig_flag.sql
--
-- PINS DOWN:
--   (A) reset_test_organisation RAISES for an Organisation whose is_test_rig
--       is not TRUE, and touches nothing.
--   (B) mark_test_organisation RAISES when the founder is not account.is_test_rig.
--   (C) For a flagged Organisation: non-founder membership rows DELETED (A29 --
--       removal no longer leaves a 'removed' tombstone the next case would have to
--       read past), live invitations revoked; founder remains; second reset is
--       idempotent.
--
-- Seat-unassign and basket-withdraw paths are exercised by the portal E2E harness
-- against staging (they need a full subscription/seat graph). This file owns the
-- HARD BOUNDARY and the member/invitation half.
--
-- Run from the repository root against a throwaway/local database with migrations
-- applied (or apply the cited files inside this transaction, as below):
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0126_reset_test_organisation.test.sql

begin;

\i supabase/migrations/0100_test_rig_account_flag.sql
\i supabase/migrations/0126_organisation_test_rig_flag.sql
\i supabase/schema/functions/mark_test_organisation.sql
\i supabase/schema/functions/reset_test_organisation.sql

do $$
declare
    v_founder      uuid := gen_random_uuid();
    v_other        uuid := gen_random_uuid();
    v_unflagged    uuid := gen_random_uuid();
    v_org_flagged  uuid := gen_random_uuid();
    v_org_plain    uuid := gen_random_uuid();
    v_invite       uuid := gen_random_uuid();
    v_rows         integer;
    v_state        public.organisation_member_state;
    v_revoked_at   timestamptz;
    v_raised       boolean;
    v_msg          text;
begin
    insert into auth.users (id, email) values
        (v_founder,   'a19-founder@test.local'),
        (v_other,     'a19-other@test.local'),
        (v_unflagged, 'a19-unflagged@test.local');
    insert into public.account (id, auth_ref) values
        (v_founder,   'a19-founder@test.local'),
        (v_other,     'a19-other@test.local'),
        (v_unflagged, 'a19-unflagged@test.local');
    update public.account set is_test_rig = true where id = v_founder;

    insert into public.organisation (id, name, billing_email, created_by, is_test_rig)
    values
        (v_org_flagged, 'A19 Flagged School', 'billing@a19-flagged.test', v_founder, true),
        (v_org_plain,   'A19 Plain School',   'billing@a19-plain.test',   v_unflagged, false);

    insert into public.organisation_membership
        (organisation_id, account_id, role, state, joined_at)
    values
        (v_org_flagged, v_founder, 'admin',  'active', now()),
        (v_org_flagged, v_other,   'member', 'active', now()),
        (v_org_plain,   v_unflagged, 'admin', 'active', now());

    insert into public.organisation_invitation
        (id, organisation_id, role, addressee_email, created_by, expiry, max_uses, used_count)
    values
        (v_invite, v_org_flagged, 'member', 'invitee@a19.test', v_founder,
         now() + interval '14 days', 1, 0);

    -- =====================================================================
    -- (A) REFUSE an unflagged Organisation, and touch NOTHING on the flagged one.
    -- =====================================================================
    v_raised := false;
    begin
        perform public.reset_test_organisation(v_org_plain);
    exception when others then
        v_raised := true;
        v_msg := sqlerrm;
    end;
    assert v_raised,
        '0126 FAILED: reset_test_organisation did NOT raise for an unflagged Organisation';
    assert v_msg like '%not a test-rig Organisation%',
        '0126 FAILED: reset raised but not with the expected refusal; got: ' || coalesce(v_msg, '<null>');

    select count(*) into v_rows
      from public.organisation_membership
     where organisation_id = v_org_flagged and account_id = v_other and state = 'active';
    assert v_rows = 1,
        '0126 FAILED: a refused reset must not touch the flagged Organisation''s members';

    -- =====================================================================
    -- (B) mark_test_organisation refuses a non-rig founder.
    -- =====================================================================
    v_raised := false;
    begin
        perform public.mark_test_organisation(v_org_plain);
    exception when others then
        v_raised := true;
        v_msg := sqlerrm;
    end;
    assert v_raised,
        '0126 FAILED: mark_test_organisation did NOT raise for a non-rig founder';
    assert v_msg like '%not a test-rig account%',
        '0126 FAILED: mark raised but not with the expected refusal; got: ' || coalesce(v_msg, '<null>');

    -- =====================================================================
    -- (C) RESET the flagged Organisation.
    -- =====================================================================
    perform public.reset_test_organisation(v_org_flagged);

    select m.state into v_state
      from public.organisation_membership m
     where m.organisation_id = v_org_flagged and m.account_id = v_founder;
    assert v_state = 'active',
        '0126 FAILED: founder membership must survive reset';

    -- A29: the row is DELETED, not flagged. A reset that left tombstones behind
    -- would hand every later E2E case a roster full of people who are not in the
    -- Organisation, which is the exact "UI menace" the hard delete exists to end.
    select count(*) into v_rows
      from public.organisation_membership m
     where m.organisation_id = v_org_flagged and m.account_id = v_other;
    assert v_rows = 0,
        '0126 FAILED: the non-founder membership row survived the reset (A29 deletes it)';

    select count(*) into v_rows
      from public.organisation_membership m
     where m.organisation_id = v_org_flagged;
    assert v_rows = 1,
        '0126 FAILED: the flagged Organisation should be back to the founder alone, got '
        || v_rows || ' membership rows';

    select i.revoked_at into v_revoked_at
      from public.organisation_invitation i
     where i.id = v_invite;
    assert v_revoked_at is not null,
        '0126 FAILED: live invitation was not revoked';

    -- Idempotent second pass. This is the assertion A29 puts real weight on:
    -- remove_organisation_member now RAISES on a second press, so a reset that
    -- re-enumerated a row it had already deleted would blow up here rather than
    -- returning quietly.
    perform public.reset_test_organisation(v_org_flagged);

    select count(*) into v_rows
      from public.organisation_membership m
     where m.organisation_id = v_org_flagged;
    assert v_rows = 1,
        '0126 FAILED: the second reset disturbed the founder-only baseline, got '
        || v_rows || ' membership rows';

    raise notice 'PASS 0126: reset_test_organisation refuses unflagged, mark refuses non-rig founder, '
                 'and a flagged Organisation resets to founder-only baseline';
end $$;

rollback;
