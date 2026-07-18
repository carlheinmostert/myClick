-- 0083_membership_admitted_at_join_window.test.sql
--
-- Transactional contract test for the Stream JOIN WINDOW (migration 0083): a member sees
-- photos published at or after their admission, and no earlier ones.
--
-- Run against a throwaway/local database after migrations through 0083:
--
--   psql "$LOCAL_DB_URL" -f supabase/tests/0083_membership_admitted_at_join_window.test.sql
--
-- TWO DELIBERATE TEST-RIG CHOICES, both of which the test lies without:
--
--   1. EXPLICIT TIMESTAMPS, never now(). The whole file runs inside one transaction, and
--      Postgres now() is transaction_timestamp() — CONSTANT for the transaction's lifetime.
--      A test that published "at now()" and admitted "at now()" would compare a value against
--      itself, `uploaded_at < admitted_at` would be false, and the test would report a green
--      run while enforcing nothing. Every instant below is therefore placed explicitly on a
--      timeline anchored at v_t0.
--
--   2. receive_scope SET EXPLICITLY TO 'all'. Clause 3 (receive_scope) can deny a blob on its
--      own — with the default 'mine' the gate only admits blobs whose subjects intersect the
--      caller's guarded persons, so a subject-less fixture blob is denied for reasons that
--      have nothing to do with the join window. Pinning scope to 'all' isolates clause 6 as
--      the only thing under test. (Note: join_click does not currently set receive_scope from
--      the Click category at all — a separate pre-existing regression of migration 0055 via
--      0063/0066, filed separately. It is not what this test is about.)
--
-- Blobs are inserted directly rather than through publish_stream_blob so uploaded_at can be
-- placed deterministically. The gate reads uploaded_at; how the row got there is irrelevant.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin      uuid := gen_random_uuid();
    v_early      uuid := gen_random_uuid();  -- admitted BEFORE the blob was published
    v_late       uuid := gen_random_uuid();  -- admitted AFTER the blob was published
    v_click      uuid := gen_random_uuid();
    v_gkv        uuid;
    v_invite     text;
    v_blob       uuid := gen_random_uuid();

    -- The timeline. now() is the transaction timestamp and never moves, so every instant is
    -- expressed as an offset from it.
    v_t0         timestamptz := now() - interval '10 days';  -- Click created
    v_t_early    timestamptz := now() - interval '7 days';   -- early member admitted
    v_t_pub      timestamptz := now() - interval '5 days';   -- the blob is published
    -- The late member is admitted by admit_member itself, which stamps now() -- i.e. 5 days
    -- AFTER v_t_pub. That is the case under test and needs no constant.

    v_deliver    boolean;
    v_admitted   timestamptz;
    v_prev       timestamptz;
    v_count      integer;
begin
    -- ---------------------------------------------------------------
    -- Fixture: a peer Click created 10 days ago, with an admin/publisher.
    -- ---------------------------------------------------------------
    insert into auth.users (id, email) values
        (v_admin, 'window-admin@test.local'),
        (v_early, 'window-early@test.local'),
        (v_late,  'window-late@test.local');

    insert into public.account (id, auth_ref) values
        (v_admin, 'window-admin@test.local'),
        (v_early, 'window-early@test.local'),
        (v_late,  'window-late@test.local');

    insert into public.click (id, name, category, created_at)
    values (v_click, 'Window Click', 'peer', v_t0);

    insert into public.group_key_version (click_id, version)
    values (v_click, 1)
    returning id into v_gkv;

    insert into public.membership
        (account_id, click_id, can_capture, is_admin, state, receive_scope, admitted_at)
    values (v_admin, v_click, true, true, 'active', 'all', v_t0);

    -- ---------------------------------------------------------------
    -- CASE A: admit_member stamps admitted_at at all.
    -- ---------------------------------------------------------------
    perform pg_temp.become(v_admin);
    v_invite := public.create_invite(v_click);

    perform pg_temp.become(v_early);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_early);

    select m.admitted_at into v_admitted
      from public.membership m
     where m.click_id = v_click and m.account_id = v_early;

    assert v_admitted is not null,
        'CASE A FAILED: admit_member did not stamp admitted_at';

    -- Place the early member's admission before publication, and pin scope (see header).
    update public.membership
       set admitted_at = v_t_early, receive_scope = 'all'
     where click_id = v_click and account_id = v_early;

    -- ---------------------------------------------------------------
    -- The blob: published 5 days ago, i.e. AFTER the early member joined.
    -- ---------------------------------------------------------------
    insert into public.stream_blob (
        id, click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext,
        consent_epoch, version, state, size_bytes
    ) values (
        v_blob, v_click, v_gkv, v_admin, v_t_pub, now() + interval '30 days',
        'stream/test/window.bin', '\x00'::bytea, '\x00'::bytea,
        0, 0, 'live', 1024
    );

    -- ---------------------------------------------------------------
    -- CASE B: a member admitted BEFORE publication CAN still see the blob.
    -- This is the day-zero half of the rule: the window must never take away.
    -- ---------------------------------------------------------------
    select public._stream_blob_deliverable_to(v_early, v_blob) into v_deliver;
    assert v_deliver,
        'CASE B FAILED: member admitted BEFORE publication cannot see the blob (the join '
        'window must not take anything away from a member who was already there)';

    -- ---------------------------------------------------------------
    -- CASE C: a member admitted AFTER publication CANNOT see the blob.
    -- This is the defect the migration exists to close.
    -- ---------------------------------------------------------------
    perform pg_temp.become(v_late);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_late);

    update public.membership
       set receive_scope = 'all'
     where click_id = v_click and account_id = v_late;

    select m.admitted_at into v_admitted
      from public.membership m
     where m.click_id = v_click and m.account_id = v_late;
    assert v_admitted > v_t_pub,
        'CASE C PRECONDITION FAILED: the late member was not stamped after publication '
        '(admitted_at=' || v_admitted || ', published=' || v_t_pub || ')';

    select public._stream_blob_deliverable_to(v_late, v_blob) into v_deliver;
    assert not v_deliver,
        'CASE C FAILED: member admitted AFTER publication can still see the back catalogue — '
        'the join window is not being enforced';

    -- ---------------------------------------------------------------
    -- CASE D: one gate, many callers. list_stream must agree with the helper.
    -- ---------------------------------------------------------------
    perform pg_temp.become(v_early);
    select s.deliverable_count into v_count from public.list_stream(v_click) s;
    assert v_count = 1,
        'CASE D FAILED: early member''s list_stream count expected 1, got ' || v_count;

    perform pg_temp.become(v_late);
    select s.deliverable_count into v_count from public.list_stream(v_click) s;
    assert v_count = 0,
        'CASE D FAILED: late member''s list_stream count expected 0, got ' || v_count;

    -- ---------------------------------------------------------------
    -- CASE E: fetch_stream_blob_ciphertext refuses the late member (same gate, other caller).
    -- ---------------------------------------------------------------
    begin
        perform * from public.fetch_stream_blob_ciphertext(v_blob);
        assert false,
            'CASE E FAILED: fetch_stream_blob_ciphertext served a blob published before the '
            'caller was admitted';
    exception when insufficient_privilege then
        null;  -- expected
    end;

    -- ---------------------------------------------------------------
    -- CASE F: the PHOTOGRAPHER always reaches their OWN blob, whatever the window says.
    -- Move the publisher's admission to after their own publish (the leave-and-rejoin shape)
    -- and confirm the own-blob exemption in clause 6 holds.
    -- ---------------------------------------------------------------
    update public.membership
       set admitted_at = now()
     where click_id = v_click and account_id = v_admin;

    select public._stream_blob_deliverable_to(v_admin, v_blob) into v_deliver;
    assert v_deliver,
        'CASE F FAILED: the photographer lost access to their OWN published blob';

    update public.membership
       set admitted_at = v_t0
     where click_id = v_click and account_id = v_admin;

    -- ---------------------------------------------------------------
    -- CASE G: an idempotent re-admit must NOT move an active member's window forward.
    -- If it did, re-running admit_member would silently amputate history a member holds.
    -- ---------------------------------------------------------------
    select m.admitted_at into v_prev
      from public.membership m
     where m.click_id = v_click and m.account_id = v_early;

    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_early);

    select m.admitted_at into v_admitted
      from public.membership m
     where m.click_id = v_click and m.account_id = v_early;

    assert v_admitted = v_prev,
        'CASE G FAILED: re-admitting an already-active member re-stamped admitted_at and cut '
        'them off from history they legitimately held';

    -- ---------------------------------------------------------------
    -- CASE H: REJOIN RE-STAMPS. THE created_at TRAP.
    -- A member who leaves and is readmitted must NOT recover their original back catalogue.
    -- membership.created_at survives the round trip untouched, so a rule written against it
    -- would hand the whole history back. admitted_at must move.
    -- ---------------------------------------------------------------
    select m.admitted_at into v_prev
      from public.membership m
     where m.click_id = v_click and m.account_id = v_early;

    update public.membership
       set state = 'left'
     where click_id = v_click and account_id = v_early;

    perform pg_temp.become(v_early);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_early);

    select m.admitted_at into v_admitted
      from public.membership m
     where m.click_id = v_click and m.account_id = v_early;

    assert v_admitted > v_prev,
        'CASE H FAILED: admitted_at was not re-stamped on readmission (was ' || v_prev ||
        ', now ' || v_admitted || ') — it must not behave like created_at';

    select public._stream_blob_deliverable_to(v_early, v_blob) into v_deliver;
    assert not v_deliver,
        'CASE H FAILED: a REJOINING member can still see a blob published before their '
        'readmission — created_at was used where admitted_at was required';

    -- ---------------------------------------------------------------
    -- CASE J: the re-blur path is NOT gated. A guardian must always be able to reach an
    -- older photo containing their own child in order to blur that child out of it.
    -- fetch_for_reblur must not consult the join window.
    -- ---------------------------------------------------------------
    assert (select position('_stream_blob_deliverable_to' in p.prosrc) = 0
              from pg_proc p where p.proname = 'fetch_for_reblur'),
        'CASE J FAILED: fetch_for_reblur now routes through the delivery gate — a guardian '
        'could be locked out of withdrawing their own child from an older photo';

    raise notice 'PASS 0083: join window enforced (cases A-H, J)';
end $$;

-- ---------------------------------------------------------------------------
-- CASE I: THE DAY-ZERO BACKFILL. Nobody already in a Click loses anything.
--
-- Reconstructs a pre-0083 membership row (admitted_at NULL, which the finished schema forbids)
-- and re-runs the migration's own backfill expression verbatim against it, asserting the row
-- lands at or before the oldest blob in its Click. The NOT NULL is dropped only inside this
-- transaction and is restored by the ROLLBACK at the end of the file.
-- ---------------------------------------------------------------------------
do $$
declare
    v_owner   uuid := gen_random_uuid();
    v_legacy  uuid := gen_random_uuid();
    v_click   uuid := gen_random_uuid();
    v_gkv     uuid;
    v_t0      timestamptz := now() - interval '90 days';
    v_t_pub   timestamptz := now() - interval '60 days';
    v_stamped timestamptz;
    v_deliver boolean;
    v_bad     integer;
begin
    insert into auth.users (id, email) values
        (v_owner,  'legacy-owner@test.local'),
        (v_legacy, 'legacy-member@test.local');
    insert into public.account (id, auth_ref) values
        (v_owner,  'legacy-owner@test.local'),
        (v_legacy, 'legacy-member@test.local');

    insert into public.click (id, name, category, created_at)
    values (v_click, 'Legacy Click', 'peer', v_t0);

    insert into public.group_key_version (click_id, version)
    values (v_click, 1) returning id into v_gkv;

    insert into public.membership
        (account_id, click_id, can_capture, is_admin, state, receive_scope, admitted_at, created_at)
    values (v_owner, v_click, true, true, 'active', 'all', v_t0, v_t0);

    -- A blob published 60 days ago, long before this migration would have run.
    insert into public.stream_blob (
        click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext,
        consent_epoch, version, state, size_bytes
    ) values (
        v_click, v_gkv, v_owner, v_t_pub, now() + interval '30 days',
        'stream/test/legacy.bin', '\x00'::bytea, '\x00'::bytea,
        0, 0, 'live', 1024
    );

    -- The legacy member: in the Click since day one, admitted_at NULL as it would have been
    -- the instant before 0083's backfill ran.
    alter table public.membership alter column admitted_at drop not null;

    insert into public.membership
        (account_id, click_id, can_capture, is_admin, state, receive_scope, created_at, admitted_at)
    values (v_legacy, v_click, false, false, 'active', 'all', v_t0 + interval '1 day', null);

    -- The migration's backfill statement, verbatim.
    update public.membership m
       set admitted_at = least(
               c.created_at,
               m.created_at,
               (select min(sb.uploaded_at)
                  from public.stream_blob sb
                 where sb.click_id = m.click_id)
           )
      from public.click c
     where c.id = m.click_id
       and m.admitted_at is null;

    select count(*) into v_bad
      from public.membership m where m.admitted_at is null;
    assert v_bad = 0,
        'CASE I FAILED: the backfill left ' || v_bad || ' membership rows with a NULL admitted_at';

    select m.admitted_at into v_stamped
      from public.membership m
     where m.click_id = v_click and m.account_id = v_legacy;

    assert v_stamped <= v_t_pub,
        'CASE I FAILED: backfilled admitted_at (' || v_stamped || ') is AFTER the oldest blob '
        'in the Click (' || v_t_pub || ') — an existing member would lose access on day zero';

    -- The behavioural statement of the same thing: the legacy member still sees the old blob.
    select public._stream_blob_deliverable_to(v_legacy, (
        select sb.id from public.stream_blob sb where sb.click_id = v_click limit 1
    )) into v_deliver;
    assert v_deliver,
        'CASE I FAILED: an existing member lost access to a pre-migration blob — the day-zero '
        'boundary was violated';

    raise notice 'PASS 0083: day-zero backfill holds, existing members lose nothing (case I)';
end $$;

rollback;
