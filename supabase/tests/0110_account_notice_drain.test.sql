-- 0110_account_notice_drain.test.sql
--
-- Contract under test: the drain that empties public.account_notice_delivery.
-- 0108 created the outbox and the enqueue helper and left the claim/mark
-- boundary deliberately unbuilt. This is that boundary.
--
--   A. A claim moves pending -> sending, bumps attempt_count, stamps locked_at,
--      and returns the routing data the sender needs: the ORGANISATION NAME and
--      the recipient's confirmed address, resolved from auth.users at claim time
--      and persisted nowhere.
--   B. The claim NEVER returns the actor (ADR-0056). The notice names the
--      organisation and never a person, so the address of the administrator who
--      withdrew the sponsorship is not in the result shape at all. Asserted
--      against the function's declared return type, so adding the column back
--      breaks this test rather than quietly shipping.
--   C. A second claim does not return the same row. Genuine `for update skip
--      locked` contention needs two sessions and this file has one, so the
--      single-session half (a freshly locked row is not re-claimable) is
--      asserted behaviourally and the lock clause itself structurally.
--   D. mark 'sent' stamps sent_at, and ONLY from 'sending'. A row nobody claimed
--      cannot be marked, and a second mark on an already-sent row is a no-op
--      returning null -- that guard is what stops a late duplicate reply from
--      resurrecting a finished notice.
--   E. A retryable failure returns to pending with bounded backoff and a legible
--      last_error.
--   F. Retries are bounded: the fifth attempt lands permanently failed.
--   G. A crashed sender does not strand a row: 'sending' past 15 minutes is
--      reclaimed and its attempt_count bumped.
--   H. THE NEWER-EVENT GUARD, and the case that matters most here. A re-arm
--      (_enqueue_account_notice's ON CONFLICT DO UPDATE) that lands mid-send
--      moves occurred_at past locked_at. Marking that row 'sent' would record an
--      event as delivered when the send that "delivered" it began before the
--      event existed. It must go back to pending instead -- immediately
--      available, no error, and NOT counted as a failed attempt. The negative
--      half is asserted too: an untouched row still marks sent normally.
--   I. An UNCONFIRMED email address is claimed WITH a reason and WITHOUT an
--      address, and marks failed carrying that reason. Never skipped: a
--      filtering join would leave the row cycling through the 15-minute reclaim
--      with nobody ever finding out.
--   J. A CLOSED account, the same.
--   K. A notice with no organisation, the same. The copy names the organisation
--      in the subject and twice in the body, so a missing name is not something
--      to paper over with a blank.
--   L. EXECUTE posture: both RPCs are service_role only. They read
--      auth.users.email, so a stray authenticated grant is an address leak.
--
-- NOTE ON ISOLATION. The claim is table-wide by design, so every case creates
-- its row immediately before claiming it rather than seeding them all up front.
-- Seeding up front would let case A's claim swallow case I's row.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin    uuid := gen_random_uuid();
    v_p1       uuid := gen_random_uuid();   -- happy path
    v_p2       uuid := gen_random_uuid();   -- retry / backoff / bounded failure
    v_p3       uuid := gen_random_uuid();   -- stale sending reclaim
    v_p4       uuid := gen_random_uuid();   -- newer-event guard
    v_p5       uuid := gen_random_uuid();   -- unconfirmed address
    v_p6       uuid := gen_random_uuid();   -- closed account
    v_p7       uuid := gen_random_uuid();   -- no organisation
    v_org      uuid;
    v_row      uuid;
    v_row2     uuid;
    v_name     text;
    v_email    text;
    v_reason   text;
    v_kind     text;
    v_state    text;
    v_mark     text;
    v_count    integer;
    v_attempts integer;
    v_locked   timestamptz;
    v_locked2  timestamptz;
    v_avail    timestamptz;
    v_sent     timestamptz;
    v_def      text;
begin
    -- -----------------------------------------------------------------------
    -- Fixtures. auth.users is where the address lives (0072 / 0081); the outbox
    -- deliberately holds none, which is the whole reason the claim has to join.
    -- -----------------------------------------------------------------------
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'and-admin@test.local', now()),
        (v_p1,    'and-p1@test.local',    now()),
        (v_p2,    'and-p2@test.local',    now()),
        (v_p3,    'and-p3@test.local',    now()),
        (v_p4,    'and-p4@test.local',    now()),
        -- Signed up, never clicked the link. This is the row that must fail loud.
        (v_p5,    'and-p5@test.local',    null),
        (v_p6,    'and-p6@test.local',    now()),
        (v_p7,    'and-p7@test.local',    now());

    perform pg_temp.become(v_admin);
    perform public.create_account('and-admin@test.local');
    perform pg_temp.become(v_p1);
    perform public.create_account('and-p1@test.local');
    perform pg_temp.become(v_p2);
    perform public.create_account('and-p2@test.local');
    perform pg_temp.become(v_p3);
    perform public.create_account('and-p3@test.local');
    perform pg_temp.become(v_p4);
    perform public.create_account('and-p4@test.local');
    perform pg_temp.become(v_p5);
    perform public.create_account('and-p5@test.local');
    perform pg_temp.become(v_p6);
    perform public.create_account('and-p6@test.local');
    perform pg_temp.become(v_p7);
    perform public.create_account('and-p7@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield Preparatory', 'billing@greenfield.test');

    -- =======================================================================
    -- A. Claim: pending -> sending, with the routing data.
    -- =======================================================================
    perform public._enqueue_account_notice(
        v_p1, 'sponsorship-withdrawn', 'email', v_org, null, v_admin);

    select delivery_id, kind, organisation_name, recipient_email, undeliverable_reason
      into v_row, v_kind, v_name, v_email, v_reason
      from public.claim_account_notice_deliveries(50)
     where delivery_id in (
             select id from public.account_notice_delivery where target_account_id = v_p1)
     limit 1;

    assert v_row is not null,
        'A FAILED: claim did not return the pending notice';
    assert v_kind = 'sponsorship-withdrawn',
        'A FAILED: wrong kind returned, got ' || coalesce(v_kind, '<null>');
    assert v_name = 'Greenfield Preparatory',
        'A FAILED: claim did not resolve the organisation name, got ' || coalesce(v_name, '<null>');
    assert v_email = 'and-p1@test.local',
        'A FAILED: claim did not resolve the confirmed address, got ' || coalesce(v_email, '<null>');
    assert v_reason is null,
        'A FAILED: a deliverable notice was flagged undeliverable: ' || coalesce(v_reason, '');

    select state, attempt_count, locked_at
      into v_state, v_attempts, v_locked
      from public.account_notice_delivery where id = v_row;

    assert v_state = 'sending',
        'A FAILED: claimed row is not sending, got ' || v_state;
    assert v_attempts = 1,
        'A FAILED: attempt_count not bumped, got ' || v_attempts;
    assert v_locked is not null,
        'A FAILED: locked_at was not stamped';

    -- =======================================================================
    -- B. The actor is not in the result shape at all (ADR-0056).
    -- =======================================================================
    select count(*) into v_count
      from information_schema.parameters
     where specific_schema = 'public'
       and specific_name in (
             select p.oid::text
               from pg_proc p
               join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public'
                and p.proname = 'claim_account_notice_deliveries')
       and parameter_mode = 'OUT'
       and parameter_name ilike '%actor%';

    assert v_count = 0,
        'B FAILED: the claim exposes an actor column; the notice must name the organisation, never a person (ADR-0056)';

    v_def := pg_get_functiondef(to_regprocedure('public.claim_account_notice_deliveries(integer)'));
    assert v_def not like '%actor_account_id%',
        'B FAILED: the claim body reads actor_account_id (ADR-0056)';

    -- =======================================================================
    -- C. A second claim does not return the same row.
    -- =======================================================================
    select count(*) into v_count
      from public.claim_account_notice_deliveries(50)
     where delivery_id = v_row;

    assert v_count = 0,
        'C FAILED: a freshly claimed row was handed out a second time';

    -- The single-session half above proves the state machine. The genuine
    -- two-session property is the lock clause, asserted structurally because a
    -- one-session test physically cannot contend with itself.
    assert v_def ilike '%for update skip locked%',
        'C FAILED: the claim does not take `for update skip locked`; two workers would double-send';

    -- =======================================================================
    -- D. mark 'sent' stamps sent_at, and only from 'sending'.
    -- =======================================================================
    v_mark := public.mark_account_notice_delivery(v_row, 'sent', null);

    select state, sent_at, locked_at, last_error
      into v_state, v_sent, v_locked, v_reason
      from public.account_notice_delivery where id = v_row;

    assert v_mark = 'sent' and v_state = 'sent',
        'D FAILED: mark did not report sent, got ' || coalesce(v_mark, '<null>');
    assert v_sent is not null,
        'D FAILED: sent_at was not stamped';
    assert v_locked is null,
        'D FAILED: locked_at was not released';
    assert v_reason is null,
        'D FAILED: a successful send left a last_error behind';

    -- Second mark on the same row: no longer 'sending', so nothing happens.
    v_mark := public.mark_account_notice_delivery(v_row, 'failed', 'a late duplicate reply');

    select state, last_error into v_state, v_reason
      from public.account_notice_delivery where id = v_row;

    assert v_mark is null,
        'D FAILED: marking an unclaimed row reported a state, got ' || coalesce(v_mark, '<null>');
    assert v_state = 'sent' and v_reason is null,
        'D FAILED: a finished notice was resurrected by a second mark';

    -- =======================================================================
    -- E. Retryable failure: back to pending with bounded backoff.
    -- =======================================================================
    perform public._enqueue_account_notice(
        v_p2, 'sponsorship-withdrawn', 'email', v_org, null, v_admin);

    select id into v_row2
      from public.account_notice_delivery where target_account_id = v_p2;

    update public.account_notice_delivery
       set state = 'sending', attempt_count = 2, locked_at = now(), available_at = now()
     where id = v_row2;

    v_mark := public.mark_account_notice_delivery(v_row2, 'pending', 'Resend 503: Service Unavailable');

    select state, available_at, locked_at, last_error
      into v_state, v_avail, v_locked, v_reason
      from public.account_notice_delivery where id = v_row2;

    assert v_mark = 'pending' and v_state = 'pending',
        'E FAILED: a retryable failure did not return to pending, got ' || coalesce(v_mark, '<null>');
    assert v_locked is null,
        'E FAILED: locked_at was not released on retry';
    assert v_reason = 'Resend 503: Service Unavailable',
        'E FAILED: the error was not legible, got ' || coalesce(v_reason, '<null>');
    -- attempt_count 2 -> 5 * 2 = 10 minutes, capped at 60.
    assert v_avail > now() + interval '9 minutes' and v_avail < now() + interval '11 minutes',
        'E FAILED: backoff was not 5 minutes per attempt, available_at is ' || v_avail;
    -- Backed off, therefore not claimable right now. This is the half that makes
    -- the backoff mean something rather than just being a column value.
    select count(*) into v_count
      from public.claim_account_notice_deliveries(50)
     where delivery_id = v_row2;
    assert v_count = 0,
        'E FAILED: a backed-off row was claimed before available_at';

    -- =======================================================================
    -- F. Retries are bounded: the fifth attempt fails permanently.
    -- =======================================================================
    update public.account_notice_delivery
       set state = 'sending', attempt_count = 5, locked_at = now()
     where id = v_row2;

    v_mark := public.mark_account_notice_delivery(v_row2, 'pending', 'Resend 429: Too Many Requests');

    select state, locked_at, last_error into v_state, v_locked, v_reason
      from public.account_notice_delivery where id = v_row2;

    assert v_mark = 'failed' and v_state = 'failed',
        'F FAILED: the fifth attempt did not become failed, got ' || coalesce(v_mark, '<null>');
    assert v_locked is null,
        'F FAILED: a permanently failed row kept its lock';
    assert v_reason = 'Resend 429: Too Many Requests',
        'F FAILED: the final error was lost, got ' || coalesce(v_reason, '<null>');

    -- =======================================================================
    -- G. A stale 'sending' row is reclaimed.
    -- =======================================================================
    perform public._enqueue_account_notice(
        v_p3, 'sponsorship-withdrawn', 'email', v_org, null, v_admin);

    select id into v_row
      from public.account_notice_delivery where target_account_id = v_p3;

    update public.account_notice_delivery
       set state = 'sending', attempt_count = 1, locked_at = now() - interval '16 minutes'
     where id = v_row;

    select delivery_id into v_row2
      from public.claim_account_notice_deliveries(50)
     where delivery_id = v_row;

    select attempt_count, locked_at into v_attempts, v_locked2
      from public.account_notice_delivery where id = v_row;

    assert v_row2 = v_row,
        'G FAILED: a sender that crashed 16 minutes ago stranded the notice forever';
    assert v_attempts = 2,
        'G FAILED: the reclaim did not bump attempt_count, got ' || v_attempts;
    assert v_locked2 > now() - interval '1 minute',
        'G FAILED: the reclaim did not refresh locked_at';

    -- A row stale by only 14 minutes is still someone else's; leave it alone.
    update public.account_notice_delivery
       set state = 'sending', locked_at = now() - interval '14 minutes'
     where id = v_row;

    select count(*) into v_count
      from public.claim_account_notice_deliveries(50)
     where delivery_id = v_row;

    assert v_count = 0,
        'G FAILED: a row locked 14 minutes ago was stolen from a live sender';

    -- =======================================================================
    -- H. THE NEWER-EVENT GUARD.
    -- =======================================================================
    perform public._enqueue_account_notice(
        v_p4, 'sponsorship-withdrawn', 'email', v_org, null, v_admin);

    select id into v_row
      from public.account_notice_delivery where target_account_id = v_p4;

    -- The send is in flight (locked a minute ago) and a re-arm has just landed,
    -- moving occurred_at past locked_at. Exactly what ON CONFLICT DO UPDATE does.
    update public.account_notice_delivery
       set state = 'sending', attempt_count = 1,
           locked_at = now() - interval '1 minute',
           occurred_at = now()
     where id = v_row;

    v_mark := public.mark_account_notice_delivery(v_row, 'sent', null);

    select state, sent_at, locked_at, last_error, available_at, attempt_count
      into v_state, v_sent, v_locked, v_reason, v_avail, v_attempts
      from public.account_notice_delivery where id = v_row;

    assert v_mark = 'pending' and v_state = 'pending',
        'H FAILED: an event that arrived mid-send was swallowed as sent, got ' || coalesce(v_mark, '<null>');
    assert v_sent is null,
        'H FAILED: sent_at was stamped for an event nobody was told about';
    assert v_locked is null,
        'H FAILED: the lock was not released';
    assert v_reason is null,
        'H FAILED: the newer-event guard recorded an error; it is not a failure';
    -- Owed NOW, not after a backoff, and not counted against the five attempts.
    assert v_avail <= now() + interval '1 second',
        'H FAILED: the re-armed notice was backed off instead of owed immediately, available_at is ' || v_avail;
    assert v_attempts = 1,
        'H FAILED: the guard consumed a retry attempt, attempt_count is ' || v_attempts;

    --    The negative half: an untouched row still marks sent normally, so the
    --    guard is a guard and not a blanket refusal.
    update public.account_notice_delivery
       set state = 'sending', locked_at = now(), occurred_at = now() - interval '5 minutes'
     where id = v_row;

    v_mark := public.mark_account_notice_delivery(v_row, 'sent', null);

    select state, sent_at into v_state, v_sent
      from public.account_notice_delivery where id = v_row;

    assert v_mark = 'sent' and v_state = 'sent' and v_sent is not null,
        'H FAILED: a row with no newer event refused to mark sent, got ' || coalesce(v_mark, '<null>');

    -- =======================================================================
    -- I. Unconfirmed address: claimed with a reason, no address, marked failed.
    -- =======================================================================
    perform public._enqueue_account_notice(
        v_p5, 'sponsorship-withdrawn', 'email', v_org, null, v_admin);

    select delivery_id, recipient_email, undeliverable_reason
      into v_row, v_email, v_reason
      from public.claim_account_notice_deliveries(50)
     where delivery_id in (
             select id from public.account_notice_delivery where target_account_id = v_p5);

    assert v_row is not null,
        'I FAILED: an undeliverable notice was SKIPPED by the claim; it would cycle through the 15-minute reclaim forever with nobody told';
    assert v_email is null,
        'I FAILED: an unconfirmed address was handed to the sender';
    assert v_reason = 'recipient email address is not confirmed',
        'I FAILED: the reason was not legible, got ' || coalesce(v_reason, '<null>');

    v_mark := public.mark_account_notice_delivery(v_row, 'failed', v_reason);

    select state, last_error into v_state, v_reason
      from public.account_notice_delivery where id = v_row;

    assert v_mark = 'failed' and v_state = 'failed',
        'I FAILED: the row did not land failed, got ' || coalesce(v_mark, '<null>');
    assert v_reason = 'recipient email address is not confirmed',
        'I FAILED: the failure carries no legible reason, got ' || coalesce(v_reason, '<null>');

    -- =======================================================================
    -- J. Closed account: same posture.
    -- =======================================================================
    perform public._enqueue_account_notice(
        v_p6, 'sponsorship-withdrawn', 'email', v_org, null, v_admin);

    perform pg_temp.become(v_p6);
    perform public.close_account();
    perform pg_temp.become(v_admin);

    select delivery_id, recipient_email, undeliverable_reason
      into v_row, v_email, v_reason
      from public.claim_account_notice_deliveries(50)
     where delivery_id in (
             select id from public.account_notice_delivery where target_account_id = v_p6);

    assert v_row is not null,
        'J FAILED: a closed account''s notice was SKIPPED by the claim rather than failed';
    assert v_email is null,
        'J FAILED: a closed account''s address was handed to the sender';
    assert v_reason = 'recipient account is closed',
        'J FAILED: the reason was not legible, got ' || coalesce(v_reason, '<null>');

    v_mark := public.mark_account_notice_delivery(v_row, 'failed', v_reason);

    select state, last_error into v_state, v_reason
      from public.account_notice_delivery where id = v_row;

    assert v_mark = 'failed' and v_state = 'failed' and v_reason = 'recipient account is closed',
        'J FAILED: the closed-account row did not land failed with its reason';

    -- =======================================================================
    -- K. No organisation: the copy cannot be written, so it fails rather than
    --    sending a sentence with a hole in it.
    -- =======================================================================
    perform public._enqueue_account_notice(
        v_p7, 'sponsorship-withdrawn', 'email', null, null, v_admin);

    select delivery_id, organisation_name, recipient_email, undeliverable_reason
      into v_row, v_name, v_email, v_reason
      from public.claim_account_notice_deliveries(50)
     where delivery_id in (
             select id from public.account_notice_delivery where target_account_id = v_p7);

    assert v_row is not null,
        'K FAILED: an organisation-less notice was skipped rather than failed';
    assert v_name is null and v_email is null,
        'K FAILED: an organisation-less notice was handed out as sendable';
    assert v_reason like 'organisation no longer exists%',
        'K FAILED: the reason was not legible, got ' || coalesce(v_reason, '<null>');

    -- =======================================================================
    -- L. EXECUTE posture. These RPCs read auth.users.email; a stray grant is an
    --    address leak, so assert the negative explicitly rather than trusting
    --    that nobody widened it.
    -- =======================================================================
    assert not has_function_privilege('authenticated',
             'public.claim_account_notice_deliveries(integer)', 'execute'),
        'L FAILED: authenticated can execute the claim; it resolves email addresses';
    assert not has_function_privilege('anon',
             'public.claim_account_notice_deliveries(integer)', 'execute'),
        'L FAILED: anon can execute the claim';
    assert has_function_privilege('service_role',
             'public.claim_account_notice_deliveries(integer)', 'execute'),
        'L FAILED: service_role cannot execute the claim; the drain cannot run';

    assert not has_function_privilege('authenticated',
             'public.mark_account_notice_delivery(uuid, text, text)', 'execute'),
        'L FAILED: authenticated can mark deliveries';
    assert not has_function_privilege('anon',
             'public.mark_account_notice_delivery(uuid, text, text)', 'execute'),
        'L FAILED: anon can mark deliveries';
    assert has_function_privilege('service_role',
             'public.mark_account_notice_delivery(uuid, text, text)', 'execute'),
        'L FAILED: service_role cannot mark deliveries; the drain cannot close a send';

    -- The outbox itself stays deny-all (0108's case M, re-asserted here because
    -- this branch is the first thing to read from it).
    select count(*) into v_count
      from pg_policies
     where schemaname = 'public' and tablename = 'account_notice_delivery';

    assert v_count = 0,
        'L FAILED: account_notice_delivery should stay deny-all RLS (no policies)';

    raise notice 'PASS 0110: account notice drain claim/mark assertions passed';
end $$;

-- ===========================================================================
-- M. THE RIG FLAG IS CARRIED OUT OF THE CLAIM.
--
-- The refusal itself lives in email-core.mjs (THE TEST-RIG REFUSAL) and can only
-- fire on what this function hands it, so a guard that is never given the flag is
-- a guard that never fires. That is the whole failure this case exists to prevent:
-- on 2026-08-22 the portal rig mailed a live sponsorship-withdrawal notice to a
-- real inbox, and nothing anywhere had an opinion about it.
--
-- Both directions are asserted. TRUE on a flagged Organisation is what makes the
-- guard work; FALSE everywhere else is what makes it safe to ship, because a real
-- school mailing a real parent must be untouched by any of it.
-- ===========================================================================
do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_p1      uuid := gen_random_uuid();
    v_p2      uuid := gen_random_uuid();
    v_org     uuid;
    v_rig_org uuid;
    v_flag    boolean;
    v_count   integer;
begin
    insert into auth.users (id, email, email_confirmed_at)
    values (v_admin, 'rig-admin@test.local', now()),
           (v_p1,    'rig-p1@test.local',    now()),
           (v_p2,    'rig-p2@test.local',    now());

    perform pg_temp.become(v_admin);
    perform public.create_account('rig-admin@test.local');
    perform pg_temp.become(v_p1);
    perform public.create_account('rig-p1@test.local');
    perform pg_temp.become(v_p2);
    perform public.create_account('rig-p2@test.local');

    perform pg_temp.become(v_admin);
    -- Distinct names from case A's Organisation: this block runs in the same
    -- transaction, and two rows sharing a name would make M3 unable to tell them apart.
    v_org     := public.create_organisation('Rivendell Primary', 'billing@rivendell.test');
    v_rig_org := public.create_organisation('M Rig Organisation', 'delivered+billing@resend.dev');

    -- Set directly rather than through mark_test_organisation: that RPC additionally
    -- requires the founder to be account.is_test_rig, which is a different rule and
    -- not what this case is about.
    update public.organisation set is_test_rig = true where id = v_rig_org;

    -- M1. A flagged Organisation reports true.
    perform public._enqueue_account_notice(
        v_p1, 'sponsorship-withdrawn', 'email', v_rig_org, null, v_admin);

    select organisation_is_test_rig into v_flag
      from public.claim_account_notice_deliveries(50)
     where delivery_id in (
             select id from public.account_notice_delivery where target_account_id = v_p1)
     limit 1;

    assert v_flag is true,
        'M FAILED: a notice from an is_test_rig Organisation did not report the flag; '
        'the email-layer refusal can never fire and the rig can mail a real person';

    -- M2. A real Organisation reports FALSE, not null. A null would be read as
    -- "not a rig" by the guard and would happen to be safe, but only by accident --
    -- the column is declared as a fact, so it is asserted as one.
    perform public._enqueue_account_notice(
        v_p2, 'sponsorship-withdrawn', 'email', v_org, null, v_admin);

    select organisation_is_test_rig into v_flag
      from public.claim_account_notice_deliveries(50)
     where delivery_id in (
             select id from public.account_notice_delivery where target_account_id = v_p2)
     limit 1;

    assert v_flag is false,
        'M FAILED: a notice from a REAL Organisation reported ' || coalesce(v_flag::text, 'null')
        || ' rather than false';

    -- M3. The two Organisations really were different rows, so M1 and M2 cannot both
    -- have been reading the same one.
    select count(*) into v_count
      from public.organisation
     where id in (v_org, v_rig_org) and is_test_rig;

    assert v_count = 1,
        'M FAILED: expected exactly one of the two Organisations to be flagged, found '
        || v_count;

    raise notice 'PASS 0110 M: the rig flag is carried out of the claim, both ways';
end $$;

rollback;
