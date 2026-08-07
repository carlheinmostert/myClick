-- 0112_upload_gate_licence_lapsed.test.sql
--
-- Contract under test: THE UPLOAD GATE MUST SAY WHY (ADR-0012 §3 / ADR-0042).
--
-- publish_stream_blob has always raised an honest sentence for a lapsed licence, carrying the
-- stable 'licence_lapsed' token. Nobody ever read it. authorize_stream_upload fires FIRST on the
-- real byte path (the device asks for a signed PUT slot before it calls publish), it answered
-- with a bare boolean, the edge function turned that into a plain 403, and the app rendered
-- "You're not allowed to publish to X right now" — to a photographer whose membership,
-- can_capture and camera are all completely intact and whose only problem is an ended trial.
--
-- This file pins the fix, and pins the parts of the OLD contract that must NOT have moved.
--
--   1. THE RAISE. Aged-out licence, everything else fine -> sqlstate 42501, the DETAIL field
--      set to 'licence_lapsed', and the token repeated inside the MESSAGE (which is the copy
--      the client can actually reach — see case 1's note on PostgREST), plus the same human
--      sentence publish_stream_blob uses.
--   2. THE PAID CONTROL. The same account with a paid PHOTOGRAPHER seat gets TRUE. Without
--      this, case 1 proves only that something refused, not that the licence is what did it.
--   3. THE ORDER. streaming_enabled is tested BEFORE the licence, matching publish_stream_blob.
--      A lapsed photographer in a streaming-OFF Click gets the STREAMING answer from both
--      gates — not "your trial ended" from one and "streaming is off" from the other.
--   4. EVERY OTHER REFUSAL STAYS A BOOLEAN. Not a member -> false. Member without can_capture
--      -> false. Streaming off -> false. The edge function's shape depends on this: false is a
--      generic 403 the client resolves per-Click from its own rows, and only the raise becomes
--      a 403 carrying a token.
--   5. THE SIGNATURE AND THE ACL DID NOT MOVE. Still exactly one overload, still
--      `returns boolean`, still EXECUTE to authenticated and to nobody else. Widening the
--      return type would have minted a second overload; a drop-and-create would have reset the
--      grants, which is how migration 0032 left create_account executable by anon for fourteen
--      migrations before anyone noticed.
--
-- Runs entirely inside a begin/rollback so nothing persists.
--
--   psql "$DB_URL" -f supabase/tests/0112_upload_gate_licence_lapsed.test.sql

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    -- The photographer under test. Eligible in both Clicks throughout: can_capture is set once
    -- and never touched again, so every refusal below has to come from the licence or from
    -- streaming, never from eligibility drifting underneath the assertion.
    v_pub       uuid := gen_random_uuid();
    -- A member with NO can_capture, for the boolean-contract case.
    v_nocap     uuid := gen_random_uuid();
    -- An account that never joins anything, for the non-member boolean-contract case.
    v_outsider  uuid := gen_random_uuid();
    v_click     uuid;   -- streaming ON
    v_dark      uuid;   -- streaming OFF, same account, same eligibility
    v_invite    text;
    v_sub       uuid := gen_random_uuid();
    v_lic       uuid := gen_random_uuid();
    v_ok        boolean;
    v_raised    boolean;
    v_errmsg    text;
    v_detail    text;
    v_sqlstate  text;
    v_count     integer;
begin
    if to_regclass('public.stream_blob') is null then
        raise exception 'SKIP: stream_blob table missing — apply the stream migrations first';
    end if;

    insert into auth.users (id, email) values
        (v_pub,      'upl-publisher@test.local'),
        (v_nocap,    'upl-nocapture@test.local'),
        (v_outsider, 'upl-outsider@test.local');

    -- create_account, not a bare account insert: it mints the free_personal signup licence as a
    -- side effect, which IS the trial this file ages out.
    perform pg_temp.become(v_pub);      perform public.create_account('upl-publisher@test.local');
    perform pg_temp.become(v_nocap);    perform public.create_account('upl-nocapture@test.local');
    perform pg_temp.become(v_outsider); perform public.create_account('upl-outsider@test.local');

    -- Two peer Clicks (peer, so streaming CAN be enabled), identical except for streaming.
    perform pg_temp.become(v_pub);
    v_click := public.create_click(encode('upl-lit'::bytea, 'base64'), 'peer');
    v_dark  := public.create_click(encode('upl-dark'::bytea, 'base64'), 'peer');
    perform public.set_streaming_enabled(v_click, true);
    -- v_dark is deliberately left streaming-OFF. That is case 3's whole apparatus.

    update public.membership
       set can_capture = true,
           capture_request_state = 'approved'
     where account_id = v_pub
       and click_id in (v_click, v_dark);

    -- The no-capture member joins the LIT Click and is admitted, but is never granted
    -- can_capture. Their licence is left untouched (in window), so if this account ever gets a
    -- licence answer instead of a plain false, the gate is testing things in the wrong order.
    v_invite := public.create_invite(v_click);
    perform pg_temp.become(v_nocap);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_pub);
    perform public.admit_member(v_click, v_nocap);

    -- =====================================================================
    -- CASE 0 — the in-window control. Everything that follows is a delta from this.
    -- BREAKING THIS looks like: a healthy, paying-by-trial photographer refused an upload
    -- slot, i.e. the gate refusing everybody. Nothing would publish at all.
    -- =====================================================================
    perform pg_temp.become(v_pub);
    v_ok := public.authorize_stream_upload(v_click);
    assert v_ok,
        'CASE 0 FAILED: an account inside its signup trial must be handed an upload slot';
    raise notice 'CASE 0 passed: in-window authorize_stream_upload = true.';

    -- ---------------------------------------------------------------------
    -- AGE THE SIGNUP TRIAL OUT. The house idiom (0042, 0106, 0108, 0111): push created_at back
    -- past the window rather than inventing an expiry column, because created_at IS the clock
    -- (there is no expiry column, deliberately — see _signup_trial_window).
    -- ---------------------------------------------------------------------
    update public.licence l
       set created_at = now() - (public._signup_trial_window() + interval '1 day')
     where l.kind = 'free_personal' and l.owner_id = v_pub;

    -- =====================================================================
    -- CASE 1 — THE RAISE. This is the whole point of the file.
    --
    -- BREAKING THIS looks like: authorize_stream_upload back to `return false` on the licence
    -- arm. The gate still refuses, nothing leaks, no orphan ciphertext is uploaded — so every
    -- security property survives and the test suite that only checks "was it refused?" stays
    -- green. What breaks is invisible from SQL: the edge function maps false to a bare 403,
    -- `requestUploadSlot` has nothing to read, and a lapsed photographer is told
    -- "You're not allowed to publish to X right now" on the one screen where they would
    -- otherwise pay us. That is the regression this case exists to catch, and the only way to
    -- catch it here is to insist the refusal SPEAKS.
    -- =====================================================================
    v_raised := false;
    begin
        v_ok := public.authorize_stream_upload(v_click);
    exception when others then
        v_raised   := true;
        v_errmsg   := sqlerrm;
        get stacked diagnostics v_sqlstate = returned_sqlstate,
                                v_detail   = pg_exception_detail;
    end;

    assert v_raised,
        'CASE 1 FAILED: authorize_stream_upload must RAISE for a lapsed licence, not answer false — '
        'a bare boolean is the bug (the app renders the generic "not allowed to publish"), got: '
        || coalesce(v_ok::text, '<null>');
    assert v_sqlstate = '42501',
        'CASE 1 FAILED: expected sqlstate 42501 (the same code publish_stream_blob uses), got: '
        || coalesce(v_sqlstate, '<none>');

    -- The DETAIL field is the structurally correct home for a machine key, so it is set.
    -- BREAKING THIS looks like: a client on a platform whose SDK *does* read DETAIL (or a future
    -- supabase-swift that fixes it) losing the classification silently.
    assert v_detail = 'licence_lapsed',
        'CASE 1 FAILED: expected detail = licence_lapsed, got: ' || coalesce(v_detail, '<none>');

    -- ...and the SAME token is repeated inside the MESSAGE, because DETAIL alone is unreadable
    -- from the shipping iOS client: PostgREST serialises Postgres DETAIL under the JSON key
    -- "details" (plural), while supabase-swift's PostgrestError declares `detail` (singular)
    -- with no CodingKeys and decodes with a plain JSONDecoder, so the property is nil for every
    -- error the app ever sees. On this arm the message travels a second hop too — the edge
    -- function copies it into its 403 body, which is where `requestUploadSlot` reads it.
    -- BREAKING THIS looks like: the classification going dead on the shipping client while the
    -- DETAIL assertion above still passes. It is asserted separately for exactly that reason.
    assert v_errmsg like '%licence_lapsed%',
        'CASE 1 FAILED: the refusal must carry the licence_lapsed token in the MESSAGE too '
        '(DETAIL is not readable from the iOS client), got: ' || coalesce(v_errmsg, '<none>');

    -- The human sentence, matched on the phrase publish_stream_blob's own test pins, so the two
    -- gates cannot drift into telling one user two different stories about one photo.
    -- BREAKING THIS looks like: the two gates' copy diverging — a user who retries and happens
    -- to trip the other gate reads a different explanation for the identical refusal.
    assert v_errmsg like '%paid photographer seat%',
        'CASE 1 FAILED: expected the same human sentence publish_stream_blob raises, naming a '
        'paid photographer seat, got: ' || coalesce(v_errmsg, '<none>');
    assert v_errmsg like '%streaming seat only lets you receive%',
        'CASE 1 FAILED: the sentence must still explain what a streaming seat does NOT buy, got: '
        || coalesce(v_errmsg, '<none>');
    raise notice 'CASE 1 passed: upload gate raised 42501, detail=licence_lapsed, token + sentence in the message.';

    -- CAPTURE IS UNTOUCHED. The product claim the whole billing overlay rests on: money stops
    -- sending, never seeing.
    -- BREAKING THIS looks like: a lapsed invoice silently switching off a parent's recognition
    -- roster, which is what took recognition 100% dark in the beta (ADR-0012).
    select count(*) into v_count
      from public.membership
     where click_id = v_click and account_id = v_pub and can_capture = true;
    assert v_count = 1,
        'CASE 1 FAILED: the licence gate must NOT disturb membership.can_capture (ADR-0012)';

    -- =====================================================================
    -- CASE 2 — THE PAID CONTROL. Same account, same Click, same membership; add a paid
    -- PHOTOGRAPHER seat and the slot comes back.
    --
    -- BREAKING THIS looks like: the gate refusing a paying customer. It is also what makes
    -- CASE 1 mean anything — without it, CASE 1 proves only that the gate said no to something,
    -- not that the licence is the thing it said no about.
    -- =====================================================================
    insert into public.subscription (id, owner_id, provider, external_ref, paid_seat_count, tier)
    values (v_sub, v_pub, 'apple_iap', 'upl-ext-photographer', 1, 'pro');
    insert into public.licence (id, kind, owner_id, assignee_id, subscription_id, product)
    values (v_lic, 'paid', v_pub, v_pub, v_sub, 'photographer');

    v_ok := public.authorize_stream_upload(v_click);
    assert v_ok,
        'CASE 2 FAILED: a paid photographer seat must restore the upload slot after the trial ends';
    raise notice 'CASE 2 passed: paid photographer seat = true, so CASE 1 refused on the licence and nothing else.';

    -- Take the paid seat away again for the ordering case below, so the account is genuinely
    -- lapsed when it walks into the dark Click.
    delete from public.licence where id = v_lic;
    delete from public.subscription where id = v_sub;

    -- =====================================================================
    -- CASE 3 — THE ORDER. streaming_enabled is checked BEFORE the licence, matching
    -- publish_stream_blob, so one photo gets one reason.
    --
    -- v_dark: streaming OFF, can_capture TRUE, licence LAPSED. Both facts are refusals; the
    -- question is which one the user is told about. publish_stream_blob answers "streaming is
    -- not enabled" (it checks streaming first). The upload gate must agree.
    --
    -- BREAKING THIS looks like: moving the licence check back above streaming_enabled. Both
    -- gates still refuse, so nothing leaks — but the two gates now disagree about WHY, and
    -- which explanation the user reads depends on which gate happened to fire first, which in
    -- turn depends on whether the device was on the real byte path or the metadata stub. The
    -- user is told to buy a seat for a Click that would refuse the photo even if they did.
    -- =====================================================================
    v_raised := false;
    begin
        v_ok := public.authorize_stream_upload(v_dark);
    exception when others then
        v_raised := true;
        v_errmsg := sqlerrm;
    end;
    assert not v_raised,
        'CASE 3 FAILED: streaming-off must be answered with a plain false, not a licence raise — '
        'the licence check is running BEFORE streaming_enabled and the two gates now disagree. got: '
        || coalesce(v_errmsg, '<none>');
    assert v_ok = false,
        'CASE 3 FAILED: a streaming-off Click must refuse the upload slot, got: '
        || coalesce(v_ok::text, '<null>');

    -- ...and the sibling gate, on the identical facts, must name the identical cause.
    v_raised := false;
    begin
        perform public.publish_stream_blob(
            v_dark,
            (select id from public.group_key_version where click_id = v_dark order by version desc limit 1),
            'stream-blobs/test/upl-dark.bin',
            encode('wrap-key'::bytea, 'base64'), encode('face-regions'::bytea, 'base64'),
            array[]::uuid[], gen_random_uuid());
    exception when others then
        v_raised   := true;
        v_errmsg   := sqlerrm;
        get stacked diagnostics v_sqlstate = returned_sqlstate;
    end;
    assert v_raised,
        'CASE 3 FAILED: publish_stream_blob must also refuse a streaming-off Click';
    assert v_errmsg like '%streaming is not enabled%',
        'CASE 3 FAILED: publish must blame streaming, got: ' || coalesce(v_errmsg, '<none>');
    assert v_errmsg not like '%licence_lapsed%',
        'CASE 3 FAILED: publish must NOT blame the licence here — the two gates have drifted, got: '
        || coalesce(v_errmsg, '<none>');
    raise notice 'CASE 3 passed: streaming-off outranks the licence in BOTH gates — one photo, one reason.';

    -- =====================================================================
    -- CASE 4 — EVERY OTHER REFUSAL IS STILL A BOOLEAN. The edge function's shape depends on it:
    -- `false` becomes a generic 403 the client resolves per-Click from its own list_my_clicks
    -- rows, and ONLY the licence raise becomes a 403 carrying a token.
    --
    -- BREAKING THIS looks like: someone "tidying" the gate so every refusal raises. The edge
    -- function's `if (authorized !== true)` branch goes dead, everything arrives through the
    -- error path, and `.forbidden` — the case whose copy names the honest per-Click cause —
    -- stops being reachable. The client would show one generic message for four conditions.
    -- =====================================================================
    perform pg_temp.become(v_outsider);
    v_raised := false;
    begin
        v_ok := public.authorize_stream_upload(v_click);
    exception when others then
        v_raised := true; v_errmsg := sqlerrm;
    end;
    assert not v_raised,
        'CASE 4 FAILED: a non-member must be refused with a boolean, not a raise, got: '
        || coalesce(v_errmsg, '<none>');
    assert v_ok = false,
        'CASE 4 FAILED: a non-member must get false, got: ' || coalesce(v_ok::text, '<null>');

    perform pg_temp.become(v_nocap);
    v_raised := false;
    begin
        v_ok := public.authorize_stream_upload(v_click);
    exception when others then
        v_raised := true; v_errmsg := sqlerrm;
    end;
    assert not v_raised,
        'CASE 4 FAILED: a member without can_capture must be refused with a boolean, not a raise, got: '
        || coalesce(v_errmsg, '<none>');
    assert v_ok = false,
        'CASE 4 FAILED: a member without can_capture must get false, got: ' || coalesce(v_ok::text, '<null>');
    raise notice 'CASE 4 passed: non-member and no-can_capture both still answer plain false.';

    -- =====================================================================
    -- CASE 5 — THE SIGNATURE AND THE ACL DID NOT MOVE.
    --
    -- BREAKING THIS looks like: widening the return type to carry a reason (a second overload
    -- appears, PostgREST picks one by argument shape, and the edge function silently calls
    -- whichever it resolves), or reaching for DROP FUNCTION ... CREATE to change it (the grants
    -- come back as the default, which is EXECUTE to PUBLIC — migration 0032 did exactly that and
    -- left create_account executable by anon for fourteen migrations).
    -- =====================================================================
    select count(*) into v_count
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'authorize_stream_upload';
    assert v_count = 1,
        'CASE 5 FAILED: authorize_stream_upload must have exactly ONE overload, found ' || v_count;

    select count(*) into v_count
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'authorize_stream_upload'
       and p.prorettype = 'boolean'::regtype;
    assert v_count = 1,
        'CASE 5 FAILED: authorize_stream_upload must still return boolean';

    assert has_function_privilege('authenticated', 'public.authorize_stream_upload(uuid)', 'EXECUTE'),
        'CASE 5 FAILED: authenticated lost EXECUTE on authorize_stream_upload';
    assert not has_function_privilege('anon', 'public.authorize_stream_upload(uuid)', 'EXECUTE'),
        'CASE 5 FAILED: anon has EXECUTE on authorize_stream_upload — the 0032 drop-and-create hazard';
    raise notice 'CASE 5 passed: one overload, returns boolean, EXECUTE to authenticated and not anon.';

    raise notice 'PASS 0112: the upload gate now says why (42501 + licence_lapsed in detail AND message), '
                 'agrees with publish on ordering, keeps every other refusal a boolean, and did not move '
                 'its signature or its ACL.';
end $$;

rollback;
