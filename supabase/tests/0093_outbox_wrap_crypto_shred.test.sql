-- 0093_outbox_wrap_crypto_shred.test.sql
--
-- Contract test for AN17/SB2: Stream crypto-shred must be TOTAL across the notification outbox.
--
-- Covers the three legs of the fix:
--   (1) retract -> _shred_blob_object nulls the outbox's wrapped_blob_key_b64 AND storage_path
--       in the same transaction (both the live pending row and a retained sent-history row);
--   (2) a delivery whose blob's wrap is null is NOT claimed by claim_stream_notification_deliveries
--       (fail-closed: no wrap on stream_blob -> no dispatch, even if the outbox copy survived);
--   (3) the shared helper _shred_outbox_wrap is idempotent and nulls every state's row.
--
-- Run against a throwaway Supabase branch database after migrations through 0093 AND a seed of
-- the canonical function files (the edited _shred_blob_object / claim_stream_notification_deliveries
-- / _shred_outbox_wrap are applied from supabase/schema/functions/ on every deploy):
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0093_outbox_wrap_crypto_shred.test.sql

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
    v_click       uuid;
    v_gkv         uuid;
    v_invite      text;
    v_blob_id     uuid;
    v_blob2_id    uuid;
    v_delivery    uuid;
    v_count       integer;
    v_wrap_b64    text;
    v_path        text;
    v_claimed_cnt integer := 0;
begin
    if to_regclass('public.stream_blob') is null then
        raise exception 'SKIP: stream_blob table missing — apply Slice D stream migrations before 0093 tests';
    end if;
    if to_regprocedure('public._shred_outbox_wrap(uuid)') is null then
        raise exception 'SKIP: _shred_outbox_wrap missing — apply 0093 + seed canonical function files';
    end if;

    insert into auth.users (id, email) values
        (v_publisher, 'an17-publisher@test.local'),
        (v_recipient, 'an17-recipient@test.local');

    -- MINT THE PRINCIPALS THROUGH create_account, not with a bare INSERT.
    -- A direct insert produces an account no real signup can produce: no
    -- free_personal licence. That was survivable while _stream_entitlement_admits
    -- carried a latent-trial arm admitting anyone with no stream_entitlement row.
    -- ADR-0042 removed that arm and the signup licence replaced it, so a
    -- hand-built recipient now holds no entitlement of any kind, the enqueue gate
    -- denies them, and the SETUP assertion below fails before this file gets
    -- anywhere near the shred it is actually testing.
    perform pg_temp.become(v_publisher); perform public.create_account('an17-publisher@test.local');
    perform pg_temp.become(v_recipient); perform public.create_account('an17-recipient@test.local');

    perform pg_temp.become(v_publisher);
    v_click := public.create_click(encode('an17-click'::bytea, 'base64'), 'peer');
    select id into v_gkv from public.group_key_version where click_id = v_click and version = 1;

    -- SB5 (migration 0097): publish_stream_blob now refuses unless the click has streaming
    -- enabled. The publisher is the click admin (create_click above), so enable it before publishing.
    perform public.set_streaming_enabled(v_click, true);

    v_invite := public.create_invite(v_click);
    perform pg_temp.become(v_recipient);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_publisher);
    perform public.admit_member(v_click, v_recipient);

    update public.membership
       set can_capture = true,
           capture_request_state = 'approved'
     where click_id = v_click
       and account_id = v_publisher;

    perform pg_temp.become(v_recipient);
    perform public.upsert_push_token('aabbccddeeff', 'sandbox', 'camera.myclick.ios.dev');

    -- Publish a blob. publish_stream_blob enqueues a pending poke for the recipient.
    perform pg_temp.become(v_publisher);
    v_blob_id := public.publish_stream_blob(
        v_click,
        v_gkv,
        'stream-blobs/test/an17-retract.bin',
        encode('wrap-key-an17'::bytea, 'base64'),
        encode('face-regions-an17'::bytea, 'base64'),
        array[]::uuid[],
        gen_random_uuid()
    );

    -- The recipient has one pending delivery carrying BOTH the wrap copy and the storage path.
    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob_id
       and target_account_id = v_recipient
       and state = 'pending'
       and wrapped_blob_key_b64 is not null
       and storage_path is not null;
    assert v_count = 1,
        'SETUP FAILED: expected one pending delivery with wrap+path, found ' || v_count;

    -- =========================================================================
    -- CASE A: RETRACT nulls the outbox copy in the same transaction.
    --   The blob is publisher-retracted (the real shred RPC -> _shred_blob_object ->
    --   _shred_outbox_wrap). The pending outbox row's wrap AND storage_path must both be null.
    -- =========================================================================
    perform public.retract_stream_blob(v_blob_id, 0);

    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob_id
       and target_account_id = v_recipient
       and wrapped_blob_key_b64 is not null;
    assert v_count = 0,
        'CASE A FAILED: outbox wrapped_blob_key_b64 survived retract (found ' || v_count || ' non-null)';

    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob_id
       and target_account_id = v_recipient
       and storage_path is not null;
    assert v_count = 0,
        'CASE A FAILED: outbox storage_path survived retract (found ' || v_count || ' non-null)';

    -- The row itself is RETAINED (fail-closed: no row deletion without a retention policy).
    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob_id
       and target_account_id = v_recipient;
    assert v_count = 1,
        'CASE A FAILED: outbox row was deleted by shred (expected retained row, found ' || v_count || ')';

    -- The blob-side wrap is also null (sanity: the shred actually happened).
    select count(*) into v_count
      from public.stream_blob
     where id = v_blob_id
       and wrapped_blob_key is null
       and state = 'shredded';
    assert v_count = 1, 'CASE A SANITY FAILED: blob not shredded';

    -- =========================================================================
    -- CASE B: POST-SHRED CLAIM DOES NOT DISPATCH (fail-closed guard).
    --   Even with the outbox row still present and state reset to pending, a claim must NOT
    --   return it, because the blob's wrapped_blob_key is null. Reset the row to pending so a
    --   stale dispatch would otherwise pick it up, then claim and assert it is excluded.
    -- =========================================================================
    update public.stream_notification_delivery
       set state = 'pending',
           locked_at = null,
           available_at = now()
     where blob_id = v_blob_id
       and target_account_id = v_recipient;

    select count(*) into v_claimed_cnt
      from public.claim_stream_notification_deliveries(100) c
     where c.blob_id = v_blob_id;
    assert v_claimed_cnt = 0,
        'CASE B FAILED: post-shred delivery was claimed for dispatch (found ' || v_claimed_cnt || ')';

    -- =========================================================================
    -- CASE C: FAIL-CLOSED EVEN IF THE OUTBOX COPY SURVIVES.
    --   The strongest adversarial case: the outbox copy is STILL POPULATED (a claim that raced
    --   ahead of the shred, or a row the helper missed), but the blob's wrap is gone. The guard
    --   keys off the BLOB's wrapped_blob_key, so dispatch must still be blocked. This proves the
    --   guard does not trust the outbox copy.
    -- =========================================================================
    update public.stream_notification_delivery
       set wrapped_blob_key_b64 = encode('stale-wrap-that-survived'::bytea, 'base64'),
           storage_path = 'stream-blobs/test/an17-stale-path.bin',
           state = 'pending',
           locked_at = null,
           available_at = now()
     where blob_id = v_blob_id
       and target_account_id = v_recipient;

    -- Confirm the adversarial setup: outbox copy present, blob wrap null.
    select count(*) into v_count
      from public.stream_notification_delivery d
      join public.stream_blob sb on sb.id = d.blob_id
     where d.blob_id = v_blob_id
       and d.wrapped_blob_key_b64 is not null
       and sb.wrapped_blob_key is null;
    assert v_count = 1, 'CASE C SETUP FAILED: adversarial row not in expected state';

    select count(*) into v_claimed_cnt
      from public.claim_stream_notification_deliveries(100) c
     where c.blob_id = v_blob_id;
    assert v_claimed_cnt = 0,
        'CASE C FAILED: delivery claimed despite blob wrap being null (outbox copy trusted) — found ' || v_claimed_cnt;

    -- =========================================================================
    -- CASE D: _shred_outbox_wrap nulls a SENT-HISTORY row too, and is idempotent.
    --   A second blob; manually mark its delivery 'sent' (history retention); shred via the
    --   helper directly; assert the sent row's wrap+path are null, the row is retained, and a
    --   second call is a no-op (no error, still null).
    -- =========================================================================
    perform pg_temp.become(v_publisher);
    v_blob2_id := public.publish_stream_blob(
        v_click,
        v_gkv,
        'stream-blobs/test/an17-history.bin',
        encode('wrap-key-hist'::bytea, 'base64'),
        encode('face-regions-hist'::bytea, 'base64'),
        array[]::uuid[],
        gen_random_uuid()
    );

    update public.stream_notification_delivery
       set state = 'sent',
           sent_at = now(),
           locked_at = null
     where blob_id = v_blob2_id
       and target_account_id = v_recipient;

    perform public._shred_outbox_wrap(v_blob2_id);

    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob2_id
       and state = 'sent'
       and (wrapped_blob_key_b64 is not null or storage_path is not null);
    assert v_count = 0,
        'CASE D FAILED: sent-history row retained a non-null wrap/path after _shred_outbox_wrap';

    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob2_id
       and state = 'sent';
    assert v_count = 1,
        'CASE D FAILED: sent-history row was deleted (expected retained, found ' || v_count || ')';

    -- Idempotent: re-run must not raise and must leave the row still nulled.
    perform public._shred_outbox_wrap(v_blob2_id);
    select count(*) into v_count
      from public.stream_notification_delivery
     where blob_id = v_blob2_id
       and (wrapped_blob_key_b64 is not null or storage_path is not null);
    assert v_count = 0,
        'CASE D FAILED: idempotent re-run of _shred_outbox_wrap left a non-null wrap/path';

    raise notice 'PASS 0093: outbox wrap crypto-shred assertions passed (retract nulls outbox copy; post-shred + adversarial claims do not dispatch; helper nulls history rows and is idempotent)';
end $$;

rollback;
