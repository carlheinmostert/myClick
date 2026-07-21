-- 0090_live_activity_token_burst_hygiene.test.sql
--
-- STANDING BEHAVIOUR GUARD -- asserts the three Live Activity token-hygiene
-- properties introduced by migration 0071 and restored by migration 0090:
--
--   1. at most one live `update` token per (account, Click), enforced on upsert;
--   2. `resolve_live_activity_push_event` purges stale update tokens on every
--      branch that returns 'start', and on no branch that returns 'update';
--   3. `list_live_activity_tokens_for_recipient` returns update tokens
--      newest-first by last_seen_at.
--
-- Run against a throwaway/local database after migrations through 0090:
--
--   psql "$LOCAL_DB_URL" -f supabase/tests/0090_live_activity_token_burst_hygiene.test.sql
--
-- NOTE ON WHEN THIS ACTUALLY RUNS: CI does NOT currently execute supabase/tests/
-- at all. A workflow to do so exists on the unmerged branch chore/ci-run-sql-tests.
-- Until that branch merges, this file is a guard you can run by hand and nothing
-- more -- it will not block a PR, and on its own it would not have caught the
-- revert it was written in response to. Merging that workflow is what turns this
-- into a real gate. Do not assume this file is protecting you until then.
--
-- ---------------------------------------------------------------------------
-- WHY THIS TEST EXISTS
-- ---------------------------------------------------------------------------
-- Migration 0071 was applied to staging and then silently reverted, because 0068
-- and 0069 were applied AFTER it in wall-clock order and carry the original
-- pre-hygiene definitions of the same three functions. `create or replace` is
-- last-writer-wins. Nothing failed, nothing alerted, and 0071 sat inert on
-- staging for sixteen days. See migration 0090's header for the full account.
--
-- That is the failure mode this guard is aimed at: a revert with no error
-- surface. The three functions kept working, kept their signatures, kept their
-- grants, and quietly lost their behaviour.
--
-- ---------------------------------------------------------------------------
-- WHY IT TESTS BEHAVIOUR AND NOT FUNCTION TEXT
-- ---------------------------------------------------------------------------
-- The cheap version of this guard greps pg_proc.prosrc for the restored clauses
-- -- `token_hex <> `, `delete from public.live_activity_push_token`, `order by`.
-- That version is a proxy, and it fails in both directions: it goes red on a
-- harmless rewrite that preserves the behaviour, and it goes green on a body
-- that contains all three strings but has, say, the ORDER BY sorting ascending.
--
-- So this test calls the functions and asserts outcomes. Outcomes are the thing
-- anyone actually cares about, and a body cannot pass these assertions without
-- genuinely implementing the hygiene -- however it happens to be written.
--
-- ---------------------------------------------------------------------------
-- ONE RIG CONSTRAINT WORTH KNOWING
-- ---------------------------------------------------------------------------
-- now() is transaction start time and is CONSTANT for the whole of this test.
-- Every row upserted here would therefore land with an identical last_seen_at,
-- which would make the ordering assertion in CASE F vacuous -- it would pass on
-- an unordered function about half the time, by luck of physical row order.
--
-- CASE F therefore writes explicit, distinct last_seen_at values with a direct
-- INSERT rather than going through upsert. The same applies to the burst-window
-- timestamps in CASES G/H/I, which are written directly so the quiet gap can be
-- positioned on either side of `now()`.

begin;

do $$
declare
    v_account   uuid := gen_random_uuid();
    v_click_a   uuid := gen_random_uuid();
    v_click_b   uuid := gen_random_uuid();
    v_count     integer;
    v_survivor  text;
    v_first_id  uuid;
    v_again_id  uuid;
    v_event     text;
    v_order     text[];
begin
    -- Fail loud if the rig is wrong rather than skipping assertions quietly --
    -- a guard that no-ops on a misconfigured database is worse than no guard.
    if to_regprocedure('public.upsert_live_activity_push_token(text,text,text,text,uuid,text,text)') is null
       or to_regprocedure('public.resolve_live_activity_push_event(uuid,uuid,integer)') is null
       or to_regprocedure('public.list_live_activity_tokens_for_recipient(uuid,uuid,text)') is null then
        raise exception
            'TEST RIG INVALID: one or more Live Activity functions do not exist. This guard '
            'must run against a database migrated through 0090.';
    end if;

    -- ---------------------------------------------------------------
    -- Fixture: one account, two Clicks. Neither RPC consults membership,
    -- so the FK targets are all that is needed here.
    -- ---------------------------------------------------------------
    insert into auth.users (id, email) values (v_account, 'la-hygiene@test.local');
    insert into public.account (id, auth_ref) values (v_account, 'la-hygiene@test.local');

    insert into public.click (id, name, category) values
        (v_click_a, 'LA Hygiene Click A', 'family'),
        (v_click_b, 'LA Hygiene Click B', 'family');

    perform set_config('request.jwt.claim.sub', v_account::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_account::text)::text, true);

    -- ===============================================================
    -- PROPERTY 1 -- one update token per (account, Click), on upsert
    -- ===============================================================

    -- CASE A: a second update token for the same Click evicts the first.
    -- This is the core of the one-update-token-per-Click rule. Without the
    -- eviction both rows survive and the dispatcher has to guess.
    perform public.upsert_live_activity_push_token(
        'aaaa01', 'sandbox', 'camera.myclick.ios.dev', 'update', v_click_a, 'activity-1');
    perform public.upsert_live_activity_push_token(
        'bbbb02', 'sandbox', 'camera.myclick.ios.dev', 'update', v_click_a, 'activity-2');

    select count(*), min(t.token_hex) into v_count, v_survivor
      from public.live_activity_push_token t
     where t.account_id = v_account and t.click_id = v_click_a and t.token_role = 'update';

    if v_count <> 1 then
        raise exception
            'FAIL A: expected exactly 1 update token for Click A after re-registration, found %. '
            'The eviction in upsert_live_activity_push_token is missing -- stale update tokens '
            'will accumulate and the dispatcher will push to a dismissed activity.', v_count;
    end if;

    if v_survivor <> 'bbbb02' then
        raise exception
            'FAIL A2: the surviving update token is % but should be the newest (bbbb02). '
            'The eviction is keeping the wrong row.', v_survivor;
    end if;

    -- CASE B: eviction is scoped to one Click and does not reach across Clicks.
    -- A user can hold a live activity per Click simultaneously; an over-broad
    -- delete would silently kill the other Click's activity.
    perform public.upsert_live_activity_push_token(
        'cccc03', 'sandbox', 'camera.myclick.ios.dev', 'update', v_click_b, 'activity-3');
    perform public.upsert_live_activity_push_token(
        'dddd04', 'sandbox', 'camera.myclick.ios.dev', 'update', v_click_a, 'activity-4');

    select count(*) into v_count
      from public.live_activity_push_token t
     where t.account_id = v_account and t.click_id = v_click_b and t.token_role = 'update';

    if v_count <> 1 then
        raise exception
            'FAIL B: Click B''s update token was destroyed by an upsert against Click A '
            '(expected 1, found %). The eviction is not scoped by click_id.', v_count;
    end if;

    -- CASE C: re-registering the SAME token is not self-destructive.
    -- This is what the `token_hex <> v_token` guard buys. Without it the delete
    -- removes the very row the upsert is about to write, and the function still
    -- appears to work -- it just churns a fresh id every heartbeat.
    v_first_id := public.upsert_live_activity_push_token(
        'eeee05', 'sandbox', 'camera.myclick.ios.dev', 'update', v_click_a, 'activity-5');
    v_again_id := public.upsert_live_activity_push_token(
        'eeee05', 'sandbox', 'camera.myclick.ios.dev', 'update', v_click_a, 'activity-5');

    if v_first_id is distinct from v_again_id then
        raise exception
            'FAIL C: re-registering the same update token returned a different id (% then %). '
            'The `token_hex <> v_token` guard is missing, so the upsert is deleting its own row.',
            v_first_id, v_again_id;
    end if;

    -- CASE D: push_to_start tokens are never touched by update-token eviction.
    -- push_to_start is per device, not per activity; evicting it would stop the
    -- Live Activity from ever launching again on that device.
    perform public.upsert_live_activity_push_token(
        'ffff06', 'sandbox', 'camera.myclick.ios.dev', 'push_to_start', null, null);
    perform public.upsert_live_activity_push_token(
        'aaaa07', 'sandbox', 'camera.myclick.ios.dev', 'update', v_click_a, 'activity-7');

    select count(*) into v_count
      from public.live_activity_push_token t
     where t.account_id = v_account and t.token_role = 'push_to_start';

    if v_count <> 1 then
        raise exception
            'FAIL D: the push_to_start token was evicted by an update-token upsert '
            '(expected 1, found %). The eviction is not filtered on token_role.', v_count;
    end if;

    -- ===============================================================
    -- PROPERTY 3 -- list returns update tokens newest-first
    -- (asserted before property 2, which clears the table)
    -- ===============================================================

    -- CASE E/F: ordering. Written with a direct INSERT and explicit last_seen_at
    -- because now() is frozen for this transaction -- see the rig note in the
    -- header. Rows are inserted OLDEST-FIRST so that physical order is the exact
    -- opposite of the expected result: an unordered function fails this
    -- deterministically rather than half the time.
    delete from public.live_activity_push_token where account_id = v_account;

    insert into public.live_activity_push_token
        (account_id, platform, environment, bundle_id, token_hex, token_role, click_id, activity_id, last_seen_at)
    values
        (v_account, 'ios', 'sandbox', 'camera.myclick.ios.dev', '0a0a01', 'update', v_click_a, 'old',    now() - interval '30 minutes'),
        (v_account, 'ios', 'sandbox', 'camera.myclick.ios.dev', '0b0b02', 'update', v_click_a, 'middle', now() - interval '10 minutes'),
        (v_account, 'ios', 'sandbox', 'camera.myclick.ios.dev', '0c0c03', 'update', v_click_a, 'newest', now());

    select array_agg(r.token_hex order by r.ordinality) into v_order
      from public.list_live_activity_tokens_for_recipient(v_account, v_click_a, 'update')
           with ordinality as r(token_hex, environment, bundle_id, token_role, click_id, activity_id, ordinality);

    if v_order <> array['0c0c03', '0b0b02', '0a0a01'] then
        raise exception
            'FAIL E: update tokens came back as % but should be newest-first '
            '(0c0c03, 0b0b02, 0a0a01). The ORDER BY in '
            'list_live_activity_tokens_for_recipient is missing or sorting the wrong way -- '
            'an unordered seq scan returns physical insertion order, i.e. the OLDEST token '
            'first, and APNs silently drops a push to a dismissed activity.',
            v_order::text;
    end if;

    -- ===============================================================
    -- PROPERTY 2 -- resolve purges stale update tokens on every 'start'
    -- ===============================================================

    -- CASE G: the `if not found` branch -- first ever poke for this recipient
    -- and Click. A leftover update token here belongs to an activity from
    -- before the session row existed and cannot be live.
    delete from public.live_activity_push_token where account_id = v_account;
    delete from public.live_activity_push_session where account_id = v_account;

    insert into public.live_activity_push_token
        (account_id, platform, environment, bundle_id, token_hex, token_role, click_id, activity_id)
    values (v_account, 'ios', 'sandbox', 'camera.myclick.ios.dev', '1a1a01', 'update', v_click_a, 'stale');

    v_event := public.resolve_live_activity_push_event(v_account, v_click_a, 900);

    if v_event <> 'start' then
        raise exception 'FAIL G1: first poke returned % but should be start', v_event;
    end if;

    select count(*) into v_count
      from public.live_activity_push_token t
     where t.account_id = v_account and t.click_id = v_click_a and t.token_role = 'update';

    if v_count <> 0 then
        raise exception
            'FAIL G2: the `if not found` branch of resolve_live_activity_push_event did not purge '
            'stale update tokens (expected 0, found %). A push-to-start is being sent while a '
            'token from a dead activity is still on file.', v_count;
    end if;

    -- CASE H: the `else` branch -- the quiet gap has elapsed, so a fresh
    -- push-to-start is owed and any surviving update token is from an activity
    -- the user no longer has on screen. This is the branch 0069 removed and the
    -- one most easily missed, because CASE G passing makes it look covered.
    delete from public.live_activity_push_token where account_id = v_account;

    update public.live_activity_push_session
       set last_poked_at = now() - interval '1 hour'
     where account_id = v_account and click_id = v_click_a;

    insert into public.live_activity_push_token
        (account_id, platform, environment, bundle_id, token_hex, token_role, click_id, activity_id)
    values (v_account, 'ios', 'sandbox', 'camera.myclick.ios.dev', '2a2a01', 'update', v_click_a, 'stale');

    v_event := public.resolve_live_activity_push_event(v_account, v_click_a, 900);

    if v_event <> 'start' then
        raise exception
            'FAIL H1: a poke one hour after the last one, with a 900s quiet gap, returned % '
            'but should be start', v_event;
    end if;

    select count(*) into v_count
      from public.live_activity_push_token t
     where t.account_id = v_account and t.click_id = v_click_a and t.token_role = 'update';

    if v_count <> 0 then
        raise exception
            'FAIL H2: the elapsed-quiet-gap branch of resolve_live_activity_push_event did not '
            'purge stale update tokens (expected 0, found %). This is the branch whose absence '
            'stops the locked-screen photo-count tile from updating during a capture burst.',
            v_count;
    end if;

    -- CASE I: the in-window branch must NOT purge. This is the other half of
    -- the property, and it is the one a careless "just delete them always" fix
    -- breaks: inside the burst window the update token is the live activity's
    -- own token and deleting it is precisely the bug.
    delete from public.live_activity_push_token where account_id = v_account;

    update public.live_activity_push_session
       set last_poked_at = now() - interval '1 minute'
     where account_id = v_account and click_id = v_click_a;

    insert into public.live_activity_push_token
        (account_id, platform, environment, bundle_id, token_hex, token_role, click_id, activity_id)
    values (v_account, 'ios', 'sandbox', 'camera.myclick.ios.dev', '3a3a01', 'update', v_click_a, 'live');

    v_event := public.resolve_live_activity_push_event(v_account, v_click_a, 900);

    if v_event <> 'update' then
        raise exception
            'FAIL I1: a poke one minute after the last one, with a 900s quiet gap, returned % '
            'but should be update', v_event;
    end if;

    select count(*) into v_count
      from public.live_activity_push_token t
     where t.account_id = v_account and t.click_id = v_click_a and t.token_role = 'update';

    if v_count <> 1 then
        raise exception
            'FAIL I2: an in-window poke destroyed the live activity''s own update token '
            '(expected 1, found %). The purge must run only on the branches that return start.',
            v_count;
    end if;

    raise notice 'PASS 0090: Live Activity token burst-hygiene assertions passed (A-I)';
end $$;

rollback;
