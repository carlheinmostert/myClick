-- 0111_shutter_licence_gate.test.sql
--
-- Contract under test: THE BILLING OVERLAY AT THE SHUTTER (ADR-0012 §3 / ADR-0042).
--
-- Money stops SENDING, never SEEING. publish_stream_blob and authorize_stream_upload now
-- require a licence that covers capture in the Click -- a paid PHOTOGRAPHER seat, or the
-- signup trial while its window is open -- while membership.can_capture (eligibility) and
-- everything the device does with the camera are left untouched.
--
--   1. An account INSIDE its signup window publishes; a blob id comes back.
--   2. The same account, licence aged out, is REFUSED: sqlstate 42501, and the message
--      carries both the stable 'licence_lapsed' token and the human sentence.
--   3. Aged out PLUS a paid PHOTOGRAPHER seat publishes again -- the paid arm is what
--      re-opens sending, so the refusal in case 2 was the licence and nothing else.
--   4. Aged out PLUS only a paid STREAMING seat is REFUSED. This is the ADR-0055
--      privilege-escalation guard applied at the ACT rather than only at the role grant:
--      a school-sponsored parent holds a receive-only R49 seat, and it must not buy the
--      R99 photographer's ability to send.
--   5. authorize_stream_upload -- the byte-plane arm -- answers TRUE in window and REFUSES
--      aged out, so a lapsed account is refused the signed PUT slot rather than uploading
--      ciphertext that no stream_blob row would ever reference. It refuses by RAISING the
--      same 42501 + 'licence_lapsed' publish raises, not by returning false; the shape of
--      that refusal and the gate's check ORDER are covered in detail by
--      0112_upload_gate_licence_lapsed.test.sql.
--   6. PLACEMENT PROOF. Publish under a publish_batch_id, age the licence out, then
--      re-publish under the SAME batch id: the original blob id must come back rather than
--      an error. The gate sits AFTER the idempotency short-circuit precisely so a batch
--      straddling the last minute of a trial cannot turn a landed publish into a failure
--      after the fact.
--
-- Runs entirely inside a begin/rollback so nothing persists.
--
--   psql "$DB_URL" -f supabase/tests/0111_shutter_licence_gate.test.sql

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    -- The photographer under test: eligible in the Click throughout, so the ONLY thing
    -- that ever changes about them is which licence they hold.
    v_pub      uuid := gen_random_uuid();
    -- The sponsored parent of case 4: same Click, same can_capture, receive-only seat.
    v_stream   uuid := gen_random_uuid();
    v_click    uuid;
    v_gkv      uuid;
    v_invite   text;
    v_blob     uuid;
    v_blob_b   uuid;   -- case 6: the blob minted under the retried batch id
    v_again    uuid;   -- case 6: what the retry hands back
    v_batch_b  uuid := gen_random_uuid();
    v_sub      uuid := gen_random_uuid();
    v_lic      uuid := gen_random_uuid();
    v_sub2     uuid := gen_random_uuid();
    v_lic2     uuid := gen_random_uuid();
    v_ok       boolean;
    v_raised   boolean;
    v_errmsg   text;
    v_sqlstate text;
    v_count    integer;
begin
    if to_regclass('public.stream_blob') is null then
        raise exception 'SKIP: stream_blob table missing — apply the stream migrations first';
    end if;

    insert into auth.users (id, email) values
        (v_pub,    'lic-publisher@test.local'),
        (v_stream, 'lic-streamer@test.local');

    -- create_account, not a bare account insert: it mints the free_personal signup licence
    -- as a side effect, which IS the trial this file is about.
    perform pg_temp.become(v_pub);    perform public.create_account('lic-publisher@test.local');
    perform pg_temp.become(v_stream); perform public.create_account('lic-streamer@test.local');

    -- Peer (non-family) Click so streaming CAN be enabled; creator is admin.
    perform pg_temp.become(v_pub);
    v_click := public.create_click(encode('lic-click'::bytea, 'base64'), 'peer');
    select id into v_gkv from public.group_key_version where click_id = v_click and version = 1;
    perform public.set_streaming_enabled(v_click, true);

    -- ELIGIBILITY IS SET ONCE AND NEVER TOUCHED AGAIN, in this file or by the gate. Every
    -- refusal below has to come from the licence, so can_capture must be unambiguously TRUE
    -- the whole way through -- otherwise a passing test would prove nothing about billing.
    update public.membership
       set can_capture = true,
           capture_request_state = 'approved'
     where click_id = v_click
       and account_id = v_pub;

    -- =====================================================================
    -- CASE 1 — inside the signup window, a publish lands.
    -- =====================================================================
    v_blob := public.publish_stream_blob(
        v_click, v_gkv, 'stream-blobs/test/lic-in-window.bin',
        encode('wrap-key'::bytea, 'base64'), encode('face-regions'::bytea, 'base64'),
        array[]::uuid[], gen_random_uuid());

    assert v_blob is not null,
        'CASE 1 FAILED: an account inside its signup trial must be able to publish';
    raise notice 'CASE 1 passed: in-window publish returned a blob id.';

    -- =====================================================================
    -- CASE 5a — the byte-plane arm agrees while the window is open.
    -- =====================================================================
    v_ok := public.authorize_stream_upload(v_click);
    assert v_ok,
        'CASE 5a FAILED: authorize_stream_upload must hand back an upload slot in window';
    raise notice 'CASE 5a passed: authorize_stream_upload = true in window.';

    -- =====================================================================
    -- CASE 6 (first half) — a publish under a batch id, made while the trial is still open.
    -- The retry after expiry is asserted below.
    -- =====================================================================
    v_blob_b := public.publish_stream_blob(
        v_click, v_gkv, 'stream-blobs/test/lic-batch.bin',
        encode('wrap-key'::bytea, 'base64'), encode('face-regions'::bytea, 'base64'),
        array[]::uuid[], v_batch_b);
    assert v_blob_b is not null,
        'CASE 6 FAILED (setup): the first publish of the batch must land while in window';

    -- ---------------------------------------------------------------------
    -- AGE THE SIGNUP TRIAL OUT. The house idiom (0042, 0106, 0108): push created_at back
    -- past the window rather than inventing an expiry column, because created_at IS the
    -- clock (there is no expiry column, deliberately — see _signup_trial_window).
    -- ---------------------------------------------------------------------
    update public.licence l
       set created_at = now() - (public._signup_trial_window() + interval '1 day')
     where l.kind = 'free_personal' and l.owner_id = v_pub;

    -- =====================================================================
    -- CASE 6 (second half) — THE PLACEMENT PROOF. Same batch id, now out of window: the
    -- ALREADY-PUBLISHED blob's id must come back, NOT an error. If the licence check were
    -- placed above the idempotency short-circuit this would raise, and a client retrying a
    -- batch that straddled the end of its trial would be told a landed publish had failed.
    -- =====================================================================
    v_again := public.publish_stream_blob(
        v_click, v_gkv, 'stream-blobs/test/lic-batch.bin',
        encode('wrap-key'::bytea, 'base64'), encode('face-regions'::bytea, 'base64'),
        array[]::uuid[], v_batch_b);

    assert v_again = v_blob_b,
        'CASE 6 FAILED: an idempotent retry after expiry must return the original blob id ('
        || coalesce(v_blob_b::text, '<null>') || '), got: ' || coalesce(v_again::text, '<null>');

    select count(*) into v_count
      from public.stream_blob where publish_batch_id = v_batch_b;
    assert v_count = 1,
        'CASE 6 FAILED: the retry must not mint a second blob for the batch, found ' || v_count;
    raise notice 'CASE 6 passed: idempotent retry after expiry returned the original blob id.';

    -- =====================================================================
    -- CASE 2 — a NEW publish, out of window, is refused fail-loud.
    -- =====================================================================
    v_raised := false;
    begin
        v_blob := public.publish_stream_blob(
            v_click, v_gkv, 'stream-blobs/test/lic-expired.bin',
            encode('wrap-key'::bytea, 'base64'), encode('face-regions'::bytea, 'base64'),
            array[]::uuid[], gen_random_uuid());
    exception when others then
        v_raised   := true;
        v_errmsg   := sqlerrm;
        get stacked diagnostics v_sqlstate = returned_sqlstate;
    end;

    assert v_raised,
        'CASE 2 FAILED: publish_stream_blob must refuse an account whose trial has expired';
    assert v_sqlstate = '42501',
        'CASE 2 FAILED: expected sqlstate 42501, got: ' || coalesce(v_sqlstate, '<none>');
    assert v_errmsg like '%paid photographer seat%',
        'CASE 2 FAILED: expected the human sentence naming a paid photographer seat, got: '
        || coalesce(v_errmsg, '<none>');
    -- The STABLE machine key. The sentence above is copy and will be rewritten; this token
    -- is what the iOS client actually matches on, so it is asserted separately.
    assert v_errmsg like '%licence_lapsed%',
        'CASE 2 FAILED: the refusal must carry the stable licence_lapsed token, got: '
        || coalesce(v_errmsg, '<none>');

    -- Nothing may have persisted from the refused publish.
    select count(*) into v_count
      from public.stream_blob
     where click_id = v_click and storage_path = 'stream-blobs/test/lic-expired.bin';
    assert v_count = 0,
        'CASE 2 FAILED: a stream_blob was persisted despite the licence refusal';

    -- CAPTURE IS UNTOUCHED. The whole product claim: money stops sending, not seeing.
    select count(*) into v_count
      from public.membership
     where click_id = v_click and account_id = v_pub and can_capture = true;
    assert v_count = 1,
        'CASE 2 FAILED: the licence gate must NOT disturb membership.can_capture (ADR-0012)';
    raise notice 'CASE 2 passed: expired trial refused at 42501; can_capture untouched.';

    -- =====================================================================
    -- CASE 5b — the byte-plane arm refuses too, so no orphan ciphertext is ever uploaded.
    -- It refuses by RAISING, not by returning false: this gate runs BEFORE publish on the
    -- real byte path, so a bare boolean here meant publish's honest sentence was never
    -- reachable and the app said "not allowed to publish" to someone whose trial ended.
    -- =====================================================================
    v_raised := false;
    begin
        v_ok := public.authorize_stream_upload(v_click);
    exception when others then
        v_raised   := true;
        v_errmsg   := sqlerrm;
        get stacked diagnostics v_sqlstate = returned_sqlstate;
    end;

    assert v_raised,
        'CASE 5b FAILED: authorize_stream_upload must refuse an upload slot once the trial has expired';
    assert v_sqlstate = '42501',
        'CASE 5b FAILED: expected sqlstate 42501, got: ' || coalesce(v_sqlstate, '<none>');
    assert v_errmsg like '%licence_lapsed%',
        'CASE 5b FAILED: the upload refusal must carry the stable licence_lapsed token, got: '
        || coalesce(v_errmsg, '<none>');
    raise notice 'CASE 5b passed: authorize_stream_upload raised 42501/licence_lapsed out of window.';

    -- =====================================================================
    -- CASE 3 — a paid PHOTOGRAPHER seat re-opens sending.
    -- =====================================================================
    insert into public.subscription (id, owner_id, provider, external_ref, paid_seat_count, tier)
    values (v_sub, v_pub, 'apple_iap', 'lic-ext-photographer', 1, 'pro');
    insert into public.licence (id, kind, owner_id, assignee_id, subscription_id, product)
    values (v_lic, 'paid', v_pub, v_pub, v_sub, 'photographer');

    v_blob := public.publish_stream_blob(
        v_click, v_gkv, 'stream-blobs/test/lic-paid.bin',
        encode('wrap-key'::bytea, 'base64'), encode('face-regions'::bytea, 'base64'),
        array[]::uuid[], gen_random_uuid());

    assert v_blob is not null,
        'CASE 3 FAILED: a paid photographer seat must restore publishing after the trial ends';
    v_ok := public.authorize_stream_upload(v_click);
    assert v_ok,
        'CASE 3 FAILED: a paid photographer seat must also restore the upload slot';
    raise notice 'CASE 3 passed: paid photographer seat re-opened publish + upload.';

    -- =====================================================================
    -- CASE 4 — a paid STREAMING seat buys NOTHING at the shutter (ADR-0055).
    -- =====================================================================
    -- The sponsored parent joins the Click and is admitted, then is given can_capture
    -- DIRECTLY rather than through accept_capture: accept_capture is itself licence-gated,
    -- so an aged-out account could not pass it, and the point of this case is an account
    -- that IS eligible and still may not send. Directly setting the flag is what isolates
    -- the licence as the only thing being tested.
    perform pg_temp.become(v_pub);
    v_invite := public.create_invite(v_click);
    perform pg_temp.become(v_stream);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_pub);
    perform public.admit_member(v_click, v_stream);

    update public.membership
       set can_capture = true,
           capture_request_state = 'approved'
     where click_id = v_click
       and account_id = v_stream;

    -- Out of window, and holding ONLY a receive seat.
    update public.licence l
       set created_at = now() - (public._signup_trial_window() + interval '1 day')
     where l.kind = 'free_personal' and l.owner_id = v_stream;

    insert into public.subscription (id, owner_id, provider, external_ref, paid_seat_count, tier)
    values (v_sub2, v_stream, 'apple_iap', 'lic-ext-streaming', 1, 'pro');
    insert into public.licence (id, kind, owner_id, assignee_id, subscription_id, product)
    values (v_lic2, 'paid', v_stream, v_stream, v_sub2, 'streaming');

    perform pg_temp.become(v_stream);
    v_raised := false;
    begin
        v_blob := public.publish_stream_blob(
            v_click, v_gkv, 'stream-blobs/test/lic-streaming-seat.bin',
            encode('wrap-key'::bytea, 'base64'), encode('face-regions'::bytea, 'base64'),
            array[]::uuid[], gen_random_uuid());
    exception when others then
        v_raised   := true;
        v_errmsg   := sqlerrm;
        get stacked diagnostics v_sqlstate = returned_sqlstate;
    end;

    assert v_raised,
        'CASE 4 FAILED: a paid STREAMING seat must NOT admit a publish — R49 cannot buy R99';
    assert v_sqlstate = '42501',
        'CASE 4 FAILED: expected sqlstate 42501, got: ' || coalesce(v_sqlstate, '<none>');
    assert v_errmsg like '%licence_lapsed%',
        'CASE 4 FAILED: expected the licence refusal, got: ' || coalesce(v_errmsg, '<none>');

    v_raised := false;
    begin
        v_ok := public.authorize_stream_upload(v_click);
    exception when others then
        v_raised   := true;
        v_errmsg   := sqlerrm;
        get stacked diagnostics v_sqlstate = returned_sqlstate;
    end;
    assert v_raised,
        'CASE 4 FAILED: a streaming-only seat must not be handed an upload slot either';
    assert v_sqlstate = '42501',
        'CASE 4 FAILED: expected sqlstate 42501 from the upload arm, got: ' || coalesce(v_sqlstate, '<none>');
    assert v_errmsg like '%licence_lapsed%',
        'CASE 4 FAILED: the upload arm must name the licence, got: ' || coalesce(v_errmsg, '<none>');

    select count(*) into v_count
      from public.stream_blob
     where storage_path = 'stream-blobs/test/lic-streaming-seat.bin';
    assert v_count = 0,
        'CASE 4 FAILED: a stream_blob was persisted for a streaming-only seat';
    raise notice 'CASE 4 passed: streaming-only seat refused at the shutter and at the upload slot.';

    raise notice 'PASS 0111: shutter licence gate verified (in-window publish, expiry refusal, paid photographer restore, streaming-seat escalation blocked, upload arm, idempotent-retry placement).';
end $$;

rollback;
