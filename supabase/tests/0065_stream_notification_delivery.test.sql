-- 0065_stream_notification_delivery.test.sql
--
-- Transactional contract test for Stream publish poke enqueue/claim.
-- Run against a throwaway Supabase branch database after migrations through 0065
-- (requires stream_blob + publish_stream_blob from Slice D on the branch):
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0065_stream_notification_delivery.test.sql

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_publisher   uuid := gen_random_uuid();
    v_recipient   uuid := gen_random_uuid();
    v_off_scope   uuid := gen_random_uuid();
    v_opted_out   uuid := gen_random_uuid();
    v_click       uuid;
    v_gkv         uuid;
    v_invite      text;
    v_blob_id     uuid;
    v_batch_id    uuid := gen_random_uuid();
    v_delivery    uuid;
    v_count       integer;
    v_available_at timestamptz;
    v_attempt_count integer;
    v_mark_state  text;
    v_storage_path text;
    v_wrapped_b64 text;
    v_claim_gkv   uuid;
    v_recent      integer;
begin
    if to_regclass('public.stream_blob') is null then
        raise exception 'SKIP: stream_blob table missing — apply Slice D stream migrations before 0065 tests';
    end if;

    insert into auth.users (id, email) values
        (v_publisher, 'stream-publisher@test.local'),
        (v_recipient, 'stream-recipient@test.local'),
        (v_off_scope, 'stream-off-scope@test.local'),
        (v_opted_out, 'stream-opted-out@test.local');

    -- MINT THE PRINCIPALS THROUGH create_account, not with a bare INSERT.
    -- This rig used to insert public.account rows directly, which produced
    -- accounts that no real signup can produce: no free_personal licence. That
    -- was survivable while _stream_entitlement_admits carried a latent-trial arm
    -- admitting anyone with no stream_entitlement row. ADR-0042 removed that arm,
    -- and the signup licence is what replaced it — so a hand-built account is now
    -- an account with no entitlement of any kind, the enqueue gate denies it, and
    -- CASE A fails with "found 0" for reasons that have nothing to do with
    -- notifications. create_account is the only thing that mints a principal that
    -- looks like a principal.
    perform pg_temp.become(v_publisher); perform public.create_account('stream-publisher@test.local');
    perform pg_temp.become(v_recipient); perform public.create_account('stream-recipient@test.local');
    perform pg_temp.become(v_off_scope); perform public.create_account('stream-off-scope@test.local');
    perform pg_temp.become(v_opted_out); perform public.create_account('stream-opted-out@test.local');

    perform pg_temp.become(v_publisher);
    v_click := public.create_click(encode('stream-click'::bytea, 'base64'), 'peer');
    select id into v_gkv from public.group_key_version where click_id = v_click and version = 1;

    v_invite := public.create_invite(v_click);

    perform pg_temp.become(v_recipient);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_off_scope);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_opted_out);
    perform public.join_click(v_invite);

    perform pg_temp.become(v_publisher);
    perform public.admit_member(v_click, v_recipient);
    perform public.admit_member(v_click, v_off_scope);
    perform public.admit_member(v_click, v_opted_out);

    update public.membership
       set can_capture = true,
           capture_request_state = 'approved'
     where click_id = v_click
       and account_id = v_publisher;

    update public.membership
       set receive_scope = 'off'
     where click_id = v_click
       and account_id = v_off_scope;

    perform public.upsert_push_token('001122aabbcc', 'sandbox', 'camera.myclick.ios.dev');
    perform pg_temp.become(v_recipient);
    perform public.upsert_push_token('aabbccddee00', 'sandbox', 'camera.myclick.ios.dev');
    perform pg_temp.become(v_off_scope);
    perform public.upsert_push_token('ffeeddccbbaa', 'sandbox', 'camera.myclick.ios.dev');
    perform pg_temp.become(v_opted_out);
    perform public.upsert_push_token('112233445566', 'sandbox', 'camera.myclick.ios.dev');

    -- CASE J0: default stream_notifications_enabled = true for new members.
    select count(*) into v_count
      from public.membership
     where click_id = v_click
       and account_id = v_recipient
       and stream_notifications_enabled = true;

    assert v_count = 1,
        'CASE J0 FAILED: new member should default stream_notifications_enabled to true';

    -- CASE J1: member opts out via self-service RPC; enqueue skips them.
    perform pg_temp.become(v_opted_out);
    perform public.set_stream_notifications_enabled(v_click, false);

    select count(*) into v_count
      from public.membership
     where click_id = v_click
       and account_id = v_opted_out
       and stream_notifications_enabled = false;

    assert v_count = 1,
        'CASE J1 FAILED: set_stream_notifications_enabled did not opt out caller';

    -- CASE J2: RPC is caller-scoped — publisher cannot flip another member's row.
    perform pg_temp.become(v_publisher);
    perform public.set_stream_notifications_enabled(v_click, true);

    select count(*) into v_count
      from public.membership
     where click_id = v_click
       and account_id = v_opted_out
       and stream_notifications_enabled = false;

    assert v_count = 1,
        'CASE J2 FAILED: publisher RPC call changed another member''s preference';

    -- CASE A: direct enqueue delivers to eligible recipients, not uploader or off-scope.
    perform pg_temp.become(v_publisher);
    insert into public.stream_blob (
        click_id, group_key_version_id, uploaded_by, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext, consent_epoch, state
    ) values (
        v_click, v_gkv, v_publisher, now() + interval '30 days',
        'stream-blobs/test/direct-enqueue.bin',
        decode('deadbeef', 'hex'), decode('cafebabe', 'hex'), 0, 'live'
    )
    returning id into v_blob_id;

    perform public._enqueue_stream_notifications(v_blob_id);

    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob_id
       and target_account_id = v_recipient
       and state = 'pending';

    assert v_count = 1,
        'CASE A FAILED: expected one pending delivery for recipient, found ' || v_count;

    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob_id
       and target_account_id in (v_publisher, v_off_scope, v_opted_out);

    assert v_count = 0,
        'CASE A FAILED: uploader, off-scope, or opted-out member received a delivery';

    -- CASE B: duplicate enqueue refreshes the live row instead of stacking.
    perform public._enqueue_stream_notifications(v_blob_id);

    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob_id
       and target_account_id = v_recipient;

    assert v_count = 1,
        'CASE B FAILED: duplicate enqueue stacked deliveries';

    -- CASE C: publish_stream_blob enqueues on a new publish.
    if to_regprocedure('public.publish_stream_blob(uuid,uuid,text,text,text,uuid[],uuid)') is not null then
        perform pg_temp.become(v_publisher);
        v_blob_id := public.publish_stream_blob(
            v_click,
            v_gkv,
            'stream-blobs/test/publish-hook.bin',
            encode('wrap-key'::bytea, 'base64'),
            encode('face-regions'::bytea, 'base64'),
            array[]::uuid[],
            v_batch_id
        );

        select count(*) into v_count
          from public.stream_notification_delivery
         where blob_id = v_blob_id
           and target_account_id = v_recipient
           and state = 'pending';

        assert v_count = 1,
            'CASE C FAILED: publish_stream_blob did not enqueue a recipient delivery';

        -- CASE D: idempotent publish retry must not stack notifications.
        perform public.publish_stream_blob(
            v_click,
            v_gkv,
            'stream-blobs/test/publish-hook.bin',
            encode('wrap-key'::bytea, 'base64'),
            encode('face-regions'::bytea, 'base64'),
            array[]::uuid[],
            v_batch_id
        );

        select count(*) into v_count
          from public.stream_notification_delivery
         where blob_id = v_blob_id
           and target_account_id = v_recipient;

        assert v_count = 1,
            'CASE D FAILED: idempotent publish retry stacked deliveries';
    else
        raise notice 'SKIP CASE C/D: publish_stream_blob not present on this branch';
    end if;

    -- CASE E: claim returns routing + opaque blob metadata (signed_url minted at dispatch).
    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob_id
       and target_account_id = v_recipient
       and state = 'pending';

    if v_count = 0 then
        update public.stream_notification_delivery
           set state = 'pending',
               locked_at = null
         where blob_id = v_blob_id
           and target_account_id = v_recipient;
    end if;

    select c.delivery_id,
           c.storage_path,
           c.wrapped_blob_key_b64,
           c.group_key_version_id,
           c.recent_count
      into v_delivery, v_storage_path, v_wrapped_b64, v_claim_gkv, v_recent
      from public.claim_stream_notification_deliveries(10) c
     where c.blob_id = v_blob_id
     limit 1;

    assert v_delivery is not null,
        'CASE E FAILED: claim did not return a stream delivery';
    assert v_storage_path is not null
       and v_wrapped_b64 is not null
       and v_claim_gkv = v_gkv
       and v_recent >= 1,
        'CASE E FAILED: claim missing blob metadata fields';

    v_mark_state := public.mark_stream_notification_delivery(v_delivery, 'sent', null);

    select count(*) into v_count
      from public.stream_notification_delivery
     where id = v_delivery
       and state = 'sent'
       and sent_at is not null;

    assert v_count = 1 and v_mark_state = 'sent',
        'CASE F FAILED: sent delivery was not marked sent';

    -- CASE G: transient failures reschedule with backoff.
    select id into v_delivery
      from public.stream_notification_delivery
     where blob_id = v_blob_id
       and target_account_id = v_recipient
       and state = 'sent'
     limit 1;

    if v_delivery is not null then
        update public.stream_notification_delivery
           set state = 'sending',
               attempt_count = 2,
               locked_at = now(),
               available_at = now(),
               sent_at = null
         where id = v_delivery;

        v_mark_state := public.mark_stream_notification_delivery(v_delivery, 'pending', 'APNs 500: InternalServerError');

        select count(*), max(available_at) into v_count, v_available_at
          from public.stream_notification_delivery
         where id = v_delivery
           and state = 'pending'
           and locked_at is null
           and last_error = 'APNs 500: InternalServerError';

        assert v_count = 1 and v_available_at > now() and v_mark_state = 'pending',
            'CASE G FAILED: retryable delivery was not rescheduled with backoff';
    end if;

    -- CASE H: stale sending rows are reclaimed.
    update public.stream_notification_delivery
       set state = 'sending',
           attempt_count = 1,
           locked_at = now() - interval '16 minutes'
     where blob_id = v_blob_id
       and target_account_id = v_recipient;

    select delivery_id into v_delivery
      from public.claim_stream_notification_deliveries(1)
     where blob_id = v_blob_id
     limit 1;

    select attempt_count into v_attempt_count
      from public.stream_notification_delivery
     where id = v_delivery;

    assert v_delivery is not null and v_attempt_count = 2,
        'CASE H FAILED: stale sending delivery was not reclaimed';

    select count(*) into v_count
      from pg_policies
     where schemaname = 'public'
       and tablename = 'stream_notification_delivery';

    assert v_count = 0,
        'CASE I FAILED: stream_notification_delivery should stay deny-all RLS (no policies)';

    raise notice 'PASS 0065: stream notification enqueue/claim assertions passed';
end $$;

rollback;
