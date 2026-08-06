-- 0097_publish_stream_blob_streaming_enabled_gate.test.sql
--
-- Transactional contract test for SECURITY FIX SB5: publish_stream_blob must
-- refuse fail-loud when the target Click is NOT streaming_enabled, matching the
-- sibling upload gate authorize_stream_upload. Runs entirely inside a
-- begin/rollback so nothing persists.
--
--   psql "$DB_URL" -f supabase/tests/0097_publish_stream_blob_streaming_enabled_gate.test.sql

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_publisher   uuid := gen_random_uuid();
    v_click       uuid;
    v_gkv         uuid;
    v_blob_id     uuid;
    v_count       integer;
    v_raised      boolean;
    v_errmsg      text;
begin
    if to_regclass('public.stream_blob') is null then
        raise exception 'SKIP: stream_blob table missing — apply the stream migrations first';
    end if;

    insert into auth.users (id, email) values
        (v_publisher, 'sb5-publisher@test.local');

    -- MINT THE PRINCIPAL THROUGH create_account, NOT A BARE account INSERT.
    --
    -- This file used to hand-build the row (`insert into public.account (id, auth_ref)`),
    -- which produces an account no real signup can produce: one with NO free_personal
    -- licence at all. That was survivable while publish_stream_blob gated only on
    -- membership + streaming_enabled. It is not survivable now that the shutter carries the
    -- ADR-0012 §3 / ADR-0042 billing overlay: with no licence of any kind, CASE 2's
    -- SUCCESSFUL publish would be refused as licence_lapsed and this file would fail for a
    -- reason that has nothing to do with the streaming gate it exists to test.
    -- create_account mints the signup trial licence as a side effect, exactly as signing up
    -- does, so the publisher below is inside its window and the ONLY gate under test is the
    -- streaming one. This is the same mint the other five test files already use.
    perform pg_temp.become(v_publisher);
    perform public.create_account('sb5-publisher@test.local');

    -- Peer (non-family) Click so streaming CAN be enabled; creator is admin.
    v_click := public.create_click(encode('sb5-click'::bytea, 'base64'), 'peer');
    select id into v_gkv from public.group_key_version where click_id = v_click and version = 1;

    -- Creator must have can_capture to pass the membership gates; the streaming
    -- gate is what we are actually exercising, so this must NOT be the blocker.
    update public.membership
       set can_capture = true,
           capture_request_state = 'approved'
     where click_id = v_click
       and account_id = v_publisher;

    -- A freshly created Click defaults to streaming_enabled = false (migration 0052).
    select count(*) into v_count
      from public.click
     where id = v_click and streaming_enabled = false;
    assert v_count = 1,
        'PRECONDITION FAILED: new peer Click should default streaming_enabled = false';

    -- CASE 1: streaming DISABLED -> publish must be refused fail-loud, and nothing
    -- may persist.
    v_raised := false;
    begin
        v_blob_id := public.publish_stream_blob(
            v_click,
            v_gkv,
            'stream-blobs/test/sb5-disabled.bin',
            encode('wrap-key'::bytea, 'base64'),
            encode('face-regions'::bytea, 'base64'),
            array[]::uuid[],
            gen_random_uuid()
        );
    exception when others then
        v_raised := true;
        v_errmsg := sqlerrm;
    end;

    assert v_raised,
        'CASE 1 FAILED: publish_stream_blob must raise when the Click is not streaming_enabled';
    assert v_errmsg like '%streaming is not enabled%',
        'CASE 1 FAILED: expected a streaming-disabled refusal, got: ' || coalesce(v_errmsg, '<none>');

    select count(*) into v_count
      from public.stream_blob
     where click_id = v_click;
    assert v_count = 0,
        'CASE 1 FAILED: a stream_blob was persisted despite streaming being disabled';

    -- CASE 2: admin enables streaming -> publish succeeds and inserts one blob.
    perform pg_temp.become(v_publisher);
    perform public.set_streaming_enabled(v_click, true);

    v_blob_id := public.publish_stream_blob(
        v_click,
        v_gkv,
        'stream-blobs/test/sb5-enabled.bin',
        encode('wrap-key'::bytea, 'base64'),
        encode('face-regions'::bytea, 'base64'),
        array[]::uuid[],
        gen_random_uuid()
    );

    assert v_blob_id is not null,
        'CASE 2 FAILED: publish_stream_blob returned null with streaming enabled';

    select count(*) into v_count
      from public.stream_blob
     where id = v_blob_id and click_id = v_click and state = 'live';
    assert v_count = 1,
        'CASE 2 FAILED: expected exactly one live stream_blob after an enabled publish, found ' || v_count;

    raise notice 'PASS 0097: SB5 streaming_enabled gate on publish_stream_blob verified (disabled=refused, enabled=published)';
end $$;

rollback;
