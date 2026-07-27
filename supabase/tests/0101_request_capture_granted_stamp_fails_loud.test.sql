-- 0101_request_capture_granted_stamp_fails_loud.test.sql
--
-- Transactional contract test for the FAIL-LOUD rule in request_capture (canonical file
-- supabase/schema/functions/request_capture.sql): asking to become a photographer RAISES when the
-- membership already carries a stamp that asserts a grant ('approved' or 'self_granted'), and stays
-- a SILENT no-op for 'requested'.
--
-- ORDINAL-PREFIXED, and the prefix is not decoration. The change under test is restated in
-- 0101_membership_activation_only_by_admit_member.sql (its section 3), alongside accept_capture's and
-- set_admin's, because all three are one change to the photographer state machine and the migration
-- ledger is what scripts/migration_function_diff.py reviews. So this is a migration-backed test and
-- takes the house naming, sharing 0101 with the migration's other test — the CI runner globs
-- supabase/tests/*.test.sql, and the ordinal-collision gate (scripts/check-migration-ordinals.py)
-- scans supabase/migrations/ only, by design.
--
-- The bare-named precedent it USED to follow, _stream_blob_deliverable_to_recipient_principal
-- .test.sql, still applies to genuinely canonical-only tests — a function change that never touches
-- the chain has no ordinal to borrow. This one does.
--
-- THE DEFECT THIS PINS DOWN. request_capture's UPDATE moves out of ('none','declined') only. A
-- membership stamped 'approved' or 'self_granted' therefore fell through it, matched zero rows, and
-- the function RETURNED VOID — indistinguishable, to the caller, from a request that was recorded.
-- The client (ClickMembersModel.requestCapture) treated the void as proof and optimistically stamped
-- '.requested', so the member's screen flipped to "Waiting for an admin.", disabled the toggle and
-- offered "Cancel request" — while the admin's queue stayed empty, because the `if found` block that
-- enqueues the notification never ran either. Cancel was a second lie: cancel_capture_request is
-- stamped on 'requested', so it no-opped too and the client then wrote '.none', reading "never
-- asked" over a server that still held 'approved'.
--
-- WHY RAISING HERE IS NOT A BREACH OF THE STATE-STAMPED-NO-OP PATTERN. The silent no-op is correct
-- for cancel_capture_request, relinquish_capture, revoke_capture and leave_click because those are
-- WITHDRAWALS: a repeat call finds the caller's goal already met, so there is nothing to report.
-- Asking is the inverse — an affirmative act that creates the consent record ADR-0025 exists to
-- capture and notifies admins — so its refused states are exactly the states where the goal is NOT
-- met and never will be by retrying. A silent no-op there is a lost write. CASE D below is the line
-- where that argument stops: 'requested' keeps its silent no-op, because asking again when you have
-- already asked IS goal-already-met.
--
-- Run from the REPOSITORY ROOT against a throwaway/local database with migrations applied:
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0101_request_capture_granted_stamp_fails_loud.test.sql
-- The \i below resolves relative to the working directory, so repo root is load-bearing.
--
-- TEST-RIG CHOICES:
--   1. THE CANONICAL FILE IS APPLIED INSIDE THIS TRANSACTION, so the test asserts the CANONICAL text
--      rather than whatever the migration chain happens to have installed. Under ADR-0050 the
--      canonical file is the single source of truth and 0058/0063 are inert history. Two things now
--      re-apply it before this test runs — 0101's section 3 in the chain, and the "Apply canonical
--      schema/functions (ADR-0050)" step in .github/workflows/supabase-sql-tests.yml — so on CI the
--      \i is an idempotent no-op. Keeping it makes the test independent of BOTH, and of apply order,
--      and it is what pins the CANONICAL file specifically: if 0101's restated copy ever drifts from
--      supabase/schema/functions/request_capture.sql, this test still asserts the file the deploy
--      applies last. The closing ROLLBACK restores whatever body was there before. Same idiom as
--      0099's test.
--   2. ONE FRESH PRINCIPAL PER CASE (0064's rule): capture_request_state accumulating from one case
--      into the next is precisely how two broken cases hid for three weeks.
--   3. Every case ASSERTS ITS PRECONDITION. request_capture is state-stamped, so a setup step that
--      silently no-opped would otherwise produce a green proving nothing.
--   4. The two shapes the RPC surface can no longer mint — (false,'approved') and
--      (false,'self_granted'), which 0099 swept and 0101 makes unmintable — are seeded by DIRECT
--      UPDATE, the way 0099's CASE G seeds the shapes its backfill exists for. They are still
--      reachable in the CLIENT as a stale in-memory row, which is the live half of this defect.

begin;

\i supabase/schema/functions/request_capture.sql

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

-- Seed one fresh principal, join, and admit. Leaves the session BECOME'd as the new member, ACTIVE
-- with (can_capture = false, 'none'). The push token matters for the notification assertions: the
-- enqueue helpers only ever write deliveries for accounts that have one, so a count of 0 has to mean
-- the guard held, not that there was nowhere to deliver.
create or replace function pg_temp.seed_active_member(
    p_account_id uuid,
    p_email      text,
    p_token_hex  text,
    p_click      uuid,
    p_invite     text,
    p_admin      uuid
) returns void
language plpgsql as $$
begin
    insert into auth.users (id, email) values (p_account_id, p_email);
    insert into public.account (id, auth_ref) values (p_account_id, p_email);

    perform pg_temp.become(p_account_id);
    perform public.upsert_push_token(p_token_hex, 'sandbox', 'camera.myclick.ios.dev');
    perform public.join_click(p_invite);

    perform pg_temp.become(p_admin);
    perform public.admit_member(p_click, p_account_id);
    perform pg_temp.become(p_account_id);
end;
$$;

create or replace function pg_temp.pair_of(p_click uuid, p_account uuid) returns text
language sql as $$
    select '(can_capture=' || m.can_capture::text || ', ' || m.capture_request_state || ')'
      from public.membership m
     where m.click_id = p_click and m.account_id = p_account;
$$;

-- How many capture-request pokes the admin has been sent ABOUT this member. request_id carries the
-- requesting account (see _enqueue_approval_notification_for_admins), which is what makes the count
-- per-member rather than per-Click.
create or replace function pg_temp.pokes_about(p_click uuid, p_account uuid) returns integer
language sql as $$
    select count(*)::integer
      from public.approval_notification_delivery d
     where d.click_id = p_click
       and d.kind = 'capture-request'
       and d.request_id = p_account;
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();
    -- ONE FRESH PRINCIPAL PER CASE.
    v_a       uuid := gen_random_uuid();   -- A: (false,'approved')     -> raises
    v_b       uuid := gen_random_uuid();   -- B: (false,'self_granted') -> raises
    v_c       uuid := gen_random_uuid();   -- C: (true,'approved')      -> raises (the stale screen)
    v_d       uuid := gen_random_uuid();   -- D: (false,'requested')    -> silent no-op, unchanged
    v_e       uuid := gen_random_uuid();   -- E: (false,'none')         -> happy path
    v_f       uuid := gen_random_uuid();   -- F: (false,'declined')     -> happy path
    v_click   uuid := gen_random_uuid();
    v_invite  text;
    v_raised  boolean;
    v_msg     text;
begin
    -- ---------------------------------------------------------------
    -- Fixture: a peer Click with one admin, who holds a push token so every capture-request poke has
    -- somewhere to land.
    -- ---------------------------------------------------------------
    insert into auth.users (id, email) values (v_admin, 'rc-admin@test.local');
    insert into public.account (id, auth_ref) values (v_admin, 'rc-admin@test.local');
    insert into public.click (id, name, category) values (v_click, 'Request Click', 'peer');
    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_admin, v_click, true, true, 'active');

    perform pg_temp.become(v_admin);
    perform public.upsert_push_token('ff0011223344', 'sandbox', 'camera.myclick.ios.dev');
    v_invite := public.create_invite(v_click);

    -- ===================================================================
    -- CASE A — (can_capture = false, 'approved') RAISES.
    --
    -- Seeded directly: 0099 swept this pair and 0101 makes it unmintable server-side, but it is still
    -- reachable in the CLIENT as a members list loaded before the sweep, and the raise is what tells
    -- such a screen the truth instead of letting it render "Waiting for an admin."
    -- ===================================================================
    perform pg_temp.seed_active_member(v_a, 'rc-a@test.local', 'aa0000000001', v_click, v_invite, v_admin);
    update public.membership set can_capture = false, capture_request_state = 'approved'
     where click_id = v_click and account_id = v_a;
    assert pg_temp.pair_of(v_click, v_a) = '(can_capture=false, approved)',
        'CASE A PRECONDITION: expected (false, approved), got ' || coalesce(pg_temp.pair_of(v_click, v_a), '<no row>');

    perform pg_temp.become(v_a);
    v_raised := false;
    begin
        perform public.request_capture(v_click);
    exception when others then
        v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised,
        'CASE A FAILED: request_capture returned void for a membership stamped ''approved''. The '
        'UPDATE matches nothing in that state, so the ask was never recorded and no admin was '
        'notified — and the caller cannot tell that from success. That is a LOST WRITE, and the '
        'client renders "Waiting for an admin" over a request nobody made.';
    assert v_msg like '%already carries a granted photographer stamp%',
        'CASE A FAILED: raised, but not with the granted-stamp refusal; got: ' || coalesce(v_msg, '<null>');
    assert pg_temp.pair_of(v_click, v_a) = '(can_capture=false, approved)',
        'CASE A FAILED: a refused request_capture wrote something; row is now '
        || coalesce(pg_temp.pair_of(v_click, v_a), '<no row>');
    assert pg_temp.pokes_about(v_click, v_a) = 0,
        'CASE A FAILED: a refused request_capture enqueued an admin poke';

    -- ===================================================================
    -- CASE B — (can_capture = false, 'self_granted') RAISES. Same shape, the other granted stamp:
    -- keying the guard on 'approved' alone would leave this one silently lost.
    -- ===================================================================
    perform pg_temp.seed_active_member(v_b, 'rc-b@test.local', 'aa0000000002', v_click, v_invite, v_admin);
    update public.membership set can_capture = false, capture_request_state = 'self_granted'
     where click_id = v_click and account_id = v_b;
    assert pg_temp.pair_of(v_click, v_b) = '(can_capture=false, self_granted)',
        'CASE B PRECONDITION: expected (false, self_granted), got ' || coalesce(pg_temp.pair_of(v_click, v_b), '<no row>');

    perform pg_temp.become(v_b);
    v_raised := false;
    begin
        perform public.request_capture(v_click);
    exception when others then
        v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised,
        'CASE B FAILED: request_capture silently no-opped on a ''self_granted'' stamp';
    assert pg_temp.pair_of(v_click, v_b) = '(can_capture=false, self_granted)',
        'CASE B FAILED: a refused request_capture wrote something';

    -- ===================================================================
    -- CASE C — (can_capture = TRUE, 'approved') RAISES. THE STALE-SCREEN CASE, and the reason the
    -- guard keys on the STAMP rather than on can_capture.
    --
    -- Two devices on one account, or one screen left open: device A asks, an admin approves, the
    -- server is (true,'approved'), and device B's loaded row still reads (false,'none') so its toggle
    -- is enabled. Tapping it used to return void and render "Waiting for an admin" over a
    -- biometric-processing capability the member ALREADY HOLDS — concealing the grant. Acquired
    -- through the REAL path here (request -> approve), so the shape under test is the one the RPC
    -- surface actually produces.
    -- ===================================================================
    perform pg_temp.seed_active_member(v_c, 'rc-c@test.local', 'aa0000000003', v_click, v_invite, v_admin);
    perform public.request_capture(v_click);
    perform pg_temp.become(v_admin);
    perform public.approve_capture(v_click, v_c);
    assert pg_temp.pair_of(v_click, v_c) = '(can_capture=true, approved)',
        'CASE C PRECONDITION: request_capture -> approve_capture did not produce (true, approved); got '
        || coalesce(pg_temp.pair_of(v_click, v_c), '<no row>');

    perform pg_temp.become(v_c);
    v_raised := false;
    begin
        perform public.request_capture(v_click);
    exception when others then
        v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised,
        'CASE C FAILED: a member who ALREADY HOLDS the photographer role was handed a silent success '
        'for asking again — the screen then says "Waiting for an admin" over a live capability. The '
        'guard must key on the STAMP, not on can_capture.';
    assert pg_temp.pair_of(v_click, v_c) = '(can_capture=true, approved)',
        'CASE C FAILED: the refused request_capture wrote something';

    -- ===================================================================
    -- CASE D — (can_capture = false, 'requested') does NOT raise, and stays a silent no-op.
    --
    -- THIS IS WHERE THE FAIL-LOUD ARGUMENT STOPS. Asking again when you have already asked is
    -- goal-already-met, and raising here would throw at a member whose request is genuinely sitting
    -- in the admin's queue after a double-tap or a retry across a timeout. Seeded by direct UPDATE
    -- rather than by calling request_capture, so the poke count starts at zero and "no NEW poke" is
    -- actually measurable.
    -- ===================================================================
    perform pg_temp.seed_active_member(v_d, 'rc-d@test.local', 'aa0000000004', v_click, v_invite, v_admin);
    update public.membership set capture_request_state = 'requested'
     where click_id = v_click and account_id = v_d;
    assert pg_temp.pair_of(v_click, v_d) = '(can_capture=false, requested)',
        'CASE D PRECONDITION: expected (false, requested), got ' || coalesce(pg_temp.pair_of(v_click, v_d), '<no row>');
    assert pg_temp.pokes_about(v_click, v_d) = 0,
        'CASE D PRECONDITION: the fixture already enqueued a poke, so "no NEW poke" is unmeasurable';

    perform pg_temp.become(v_d);
    perform public.request_capture(v_click);   -- must NOT raise

    assert pg_temp.pair_of(v_click, v_d) = '(can_capture=false, requested)',
        'CASE D FAILED: the no-op wrote something; row is now '
        || coalesce(pg_temp.pair_of(v_click, v_d), '<no row>');
    assert pg_temp.pokes_about(v_click, v_d) = 0,
        'CASE D FAILED: re-asking on an OUTSTANDING request re-poked the admin — the `if found` guard '
        'is what stops a double-tap spamming the approval queue';

    -- ===================================================================
    -- CASE E — (false,'none') still transitions and still enqueues. The happy path, untouched.
    -- ===================================================================
    perform pg_temp.seed_active_member(v_e, 'rc-e@test.local', 'aa0000000005', v_click, v_invite, v_admin);
    assert pg_temp.pair_of(v_click, v_e) = '(can_capture=false, none)',
        'CASE E PRECONDITION: a freshly admitted member should hold (false, none), got '
        || coalesce(pg_temp.pair_of(v_click, v_e), '<no row>');

    perform public.request_capture(v_click);
    assert pg_temp.pair_of(v_click, v_e) = '(can_capture=false, requested)',
        'CASE E FAILED: the happy path stopped transitioning; row is now '
        || coalesce(pg_temp.pair_of(v_click, v_e), '<no row>');
    assert pg_temp.pokes_about(v_click, v_e) = 1,
        'CASE E FAILED: expected exactly one capture-request poke to the admin, got '
        || pg_temp.pokes_about(v_click, v_e) || ' — the new guard must not have moved the SELECT '
        'after the UPDATE, where SELECT INTO would clobber FOUND and silence the notification';

    -- ===================================================================
    -- CASE F — (false,'declined') still transitions and still enqueues. The other happy path: a
    -- declined member may ask again, which is exactly why 0099 resets an exit to 'none' and not to
    -- 'declined'.
    -- ===================================================================
    perform pg_temp.seed_active_member(v_f, 'rc-f@test.local', 'aa0000000006', v_click, v_invite, v_admin);
    perform public.request_capture(v_click);
    perform pg_temp.become(v_admin);
    perform public.decline_capture(v_click, v_f);
    assert pg_temp.pair_of(v_click, v_f) = '(can_capture=false, declined)',
        'CASE F PRECONDITION: decline_capture silently no-opped; got '
        || coalesce(pg_temp.pair_of(v_click, v_f), '<no row>');

    perform pg_temp.become(v_f);
    perform public.request_capture(v_click);
    assert pg_temp.pair_of(v_click, v_f) = '(can_capture=false, requested)',
        'CASE F FAILED: a DECLINED member can no longer re-request; row is now '
        || coalesce(pg_temp.pair_of(v_click, v_f), '<no row>');
    assert pg_temp.pokes_about(v_click, v_f) = 2,
        'CASE F FAILED: expected two capture-request pokes (the original ask and the re-ask), got '
        || pg_temp.pokes_about(v_click, v_f);

    raise notice 'PASS request_capture: raises on a granted stamp (approved / self_granted, with or '
                 'without can_capture), stays a silent no-op on an outstanding request, and both '
                 'happy paths still transition and still notify.';
end $$;

rollback;
