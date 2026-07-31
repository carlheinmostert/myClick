-- _stream_blob_deliverable_to_recipient_principal.test.sql
--
-- Transactional contract test for the RECIPIENT-PRINCIPAL rule in the delivery gate
-- (SB1, canonical file supabase/schema/functions/_stream_blob_deliverable_to.sql):
-- EVERY clause of _stream_blob_deliverable_to is evaluated for p_account_id, the recipient
-- being gated — including the asymmetric school-Click 'all'-narrowing.
--
-- THE DEFECT THIS PINS DOWN. The narrowing used to call public.is_admin(p_click_id), which
-- resolves auth.uid() — the SESSION identity. On the notification enqueue path
-- (publish_stream_blob -> _enqueue_stream_notifications ->
-- _stream_notification_recipient_eligible(m.account_id, ...) -> this gate) auth.uid() is the
-- PUBLISHER while p_account_id iterates recipients. An admin publisher therefore made every
-- ordinary school parent with receive_scope='all' pass the narrowing (over-delivery of
-- signed_url + wrapped_blob_key pokes for photos not of their child), and a non-admin
-- publisher symmetrically stripped pokes from genuinely entitled school admins
-- (under-delivery). The fix reads is_admin off the recipient's own membership row.
--
-- Run from the REPOSITORY ROOT against a throwaway/local database with migrations applied:
--
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/_stream_blob_deliverable_to_recipient_principal.test.sql
--
-- The \i below resolves relative to the working directory, so repo root is load-bearing
-- (the CI workflow already runs psql from repo root).
--
-- TEST-RIG CHOICES:
--
--   1. THE CANONICAL FILE IS APPLIED INSIDE THIS TRANSACTION. The CI harness builds its
--      database from the migration chain alone and does not (yet) apply
--      supabase/schema/functions/; the migration-chain body of this gate is the pre-fix 0086
--      text. Under ADR-0050 the canonical file is the single source of truth and migrations
--      0044/0086 are inert history, so this test asserts the canonical text: it re-applies
--      the file first, transactionally, and the closing ROLLBACK restores whatever body the
--      harness had. On a database where the canonical files are already applied (deploy, or
--      a local `supabase db reset` via [db.seed]) the \i is an idempotent no-op.
--
--   2. EXPLICIT TIMESTAMPS, never bare now(), for the same reason as the 0086 test: now()
--      is constant for the transaction, so admission and publication instants are placed
--      explicitly on a timeline to keep clause 6 (the join window) out of the way.
--
--   3. Blobs are inserted directly rather than through publish_stream_blob so uploaded_by
--      and uploaded_at are pinned deterministically. The gate and the enqueue helper read
--      the row; how it got there is irrelevant.

begin;

\i supabase/schema/functions/_stream_blob_deliverable_to.sql

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    -- The school Click's cast.
    v_staff        uuid := gen_random_uuid();  -- admin + photographer; publishes the blob
    v_staff2       uuid := gen_random_uuid();  -- a second admin; entitled to full 'all'
    v_parent       uuid := gen_random_uuid();  -- ordinary member, scope 'all', guards child A
    v_other_parent uuid := gen_random_uuid();  -- ordinary member, scope 'mine', guards child B
    v_child_a      uuid := gen_random_uuid();  -- NOT in the blob
    v_child_b      uuid := gen_random_uuid();  -- the blob's only subject
    v_click        uuid := gen_random_uuid();
    v_gkv          uuid;
    v_blob         uuid := gen_random_uuid();

    -- Timeline: everyone admitted at v_t0, blob published later at v_t_pub, so clause 6
    -- admits every recipient and the school narrowing is the only clause under test.
    v_t0           timestamptz := now() - interval '10 days';
    v_t_pub        timestamptz := now() - interval '5 days';

    v_deliver      boolean;
    v_enqueued     integer;
    v_rows         integer;
begin
    -- ---------------------------------------------------------------
    -- Fixture: a SCHOOL Click (asymmetric shape) with two admins and two parents.
    -- ---------------------------------------------------------------
    insert into auth.users (id, email) values
        (v_staff,        'principal-staff@test.local'),
        (v_staff2,       'principal-staff2@test.local'),
        (v_parent,       'principal-parent@test.local'),
        (v_other_parent, 'principal-other-parent@test.local');

    -- MINT THE PRINCIPALS THROUGH create_account, not with a bare INSERT. Every
    -- other row in this fixture is inserted directly and deliberately (rig choices
    -- 2 and 3 above: explicit timestamps, pinned uploaded_by) — the ACCOUNTS are
    -- the exception, because a direct insert produces an account no real signup
    -- can produce: no free_personal licence. That was survivable while
    -- _stream_entitlement_admits carried a latent-trial arm admitting anyone with
    -- no stream_entitlement row. ADR-0042 removed that arm and the signup licence
    -- replaced it, so a hand-built recipient holds no entitlement of any kind and
    -- _stream_notification_recipient_eligible denies them — which would make CASE
    -- C count zero deliveries for everybody and report it as an over/under-delivery
    -- verdict about the school narrowing, the one thing this file exists to pin.
    perform pg_temp.become(v_staff);        perform public.create_account('principal-staff@test.local');
    perform pg_temp.become(v_staff2);       perform public.create_account('principal-staff2@test.local');
    perform pg_temp.become(v_parent);       perform public.create_account('principal-parent@test.local');
    perform pg_temp.become(v_other_parent); perform public.create_account('principal-other-parent@test.local');

    insert into public.click (id, name, category, created_at)
    values (v_click, 'Principal School Click', 'school', v_t0);

    insert into public.group_key_version (click_id, version)
    values (v_click, 1)
    returning id into v_gkv;

    insert into public.membership
        (account_id, click_id, can_capture, is_admin, state, receive_scope, admitted_at)
    values
        (v_staff,        v_click, true,  true,  'active', 'all',  v_t0),
        (v_staff2,       v_click, false, true,  'active', 'all',  v_t0),
        (v_parent,       v_click, false, false, 'active', 'all',  v_t0),
        (v_other_parent, v_click, false, false, 'active', 'mine', v_t0);

    insert into public.person (id, display_name) values
        (v_child_a, 'Child A'),
        (v_child_b, 'Child B');

    insert into public.guardianship (account_id, person_id, role) values
        (v_parent,       v_child_a, 'primary'),
        (v_other_parent, v_child_b, 'primary');

    -- The blob: published by the admin photographer; its ONLY subject is child B.
    insert into public.stream_blob (
        id, click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext,
        consent_epoch, version, state, size_bytes
    ) values (
        v_blob, v_click, v_gkv, v_staff, v_t_pub, now() + interval '30 days',
        'stream/test/principal.bin', '\x00'::bytea, '\x00'::bytea,
        0, 0, 'live', 1024
    );

    insert into public.stream_blob_subject (blob_id, person_id)
    values (v_blob, v_child_b);

    -- Push tokens for everyone who could be poked (the enqueue join requires one).
    insert into public.push_token (account_id, environment, bundle_id, token_hex) values
        (v_staff2,       'sandbox', 'com.test.myclick', 'aa01'),
        (v_parent,       'sandbox', 'com.test.myclick', 'aa02'),
        (v_other_parent, 'sandbox', 'com.test.myclick', 'aa03');

    -- ---------------------------------------------------------------
    -- CASE A: OVER-DELIVERY. Session = the ADMIN publisher; recipient = an ordinary
    -- parent with scope 'all' who guards NONE of the blob's subjects. The narrowing
    -- must hold the PARENT to just-mine regardless of who the session is.
    -- Pre-fix this returned TRUE: is_admin() saw the publisher's admin bit.
    -- ---------------------------------------------------------------
    perform pg_temp.become(v_staff);
    select public._stream_blob_deliverable_to(v_parent, v_blob) into v_deliver;
    assert not v_deliver,
        'CASE A FAILED: with an ADMIN session, an ordinary school parent (scope ''all'', '
        'guarding none of the subjects) passed the school narrowing — the gate is reading '
        'the SESSION''s admin bit, not the recipient''s (over-delivery)';

    -- ---------------------------------------------------------------
    -- CASE B: UNDER-DELIVERY. Session = a NON-ADMIN member; recipient = a school admin
    -- with scope 'all'. The admin recipient is entitled to full 'all' regardless of who
    -- the session is. Pre-fix this returned FALSE: is_admin() saw the non-admin session.
    -- ---------------------------------------------------------------
    perform pg_temp.become(v_parent);
    select public._stream_blob_deliverable_to(v_staff2, v_blob) into v_deliver;
    assert v_deliver,
        'CASE B FAILED: with a NON-ADMIN session, a school ADMIN recipient (scope ''all'') '
        'was narrowed to just-mine — the gate is reading the SESSION''s admin bit, not the '
        'recipient''s (under-delivery)';

    -- ---------------------------------------------------------------
    -- CASE C: THE ENQUEUE PATH. Session = the ADMIN publisher (exactly the shape of
    -- publish_stream_blob -> _enqueue_stream_notifications). Expected rows:
    --   v_parent        -> ZERO   (scope 'all' narrowed to just-mine; guards no subject)
    --   v_staff2        -> one    (admin recipient, full 'all')
    --   v_other_parent  -> one    (scope 'mine'; guards the subject)
    --   v_staff         -> zero   (the publisher is excluded by uploaded_by)
    -- ---------------------------------------------------------------
    perform pg_temp.become(v_staff);
    select public._enqueue_stream_notifications(v_blob) into v_enqueued;

    select count(*) into v_rows
      from public.stream_notification_delivery d
     where d.blob_id = v_blob and d.target_account_id = v_parent;
    assert v_rows = 0,
        'CASE C FAILED: _enqueue_stream_notifications enqueued ' || v_rows || ' poke(s) for '
        'an ordinary school parent guarding none of the blob''s subjects — over-delivery of '
        'signed_url + wrapped_blob_key pokes under an admin publisher session';

    select count(*) into v_rows
      from public.stream_notification_delivery d
     where d.blob_id = v_blob and d.target_account_id = v_staff2;
    assert v_rows = 1,
        'CASE C FAILED: expected exactly 1 delivery row for the admin recipient, got ' || v_rows;

    select count(*) into v_rows
      from public.stream_notification_delivery d
     where d.blob_id = v_blob and d.target_account_id = v_other_parent;
    assert v_rows = 1,
        'CASE C FAILED: expected exactly 1 delivery row for the ''mine''-scope guardian of '
        'the blob''s subject, got ' || v_rows;

    assert v_enqueued = 2,
        'CASE C FAILED: _enqueue_stream_notifications reported ' || v_enqueued ||
        ' deliveries, expected 2 (the admin + the subject''s guardian)';

    -- ---------------------------------------------------------------
    -- CASE D: IDENTITY-COINCIDENT CALLS ARE UNCHANGED. When session = recipient (the
    -- list_stream / fetch_stream_blob_ciphertext shape) the fix must alter nothing:
    -- the parent is still narrowed, the admin still is not.
    -- ---------------------------------------------------------------
    perform pg_temp.become(v_parent);
    select public._stream_blob_deliverable_to(v_parent, v_blob) into v_deliver;
    assert not v_deliver,
        'CASE D FAILED: identity-coincident parent call changed behaviour — an ordinary '
        'school parent reading their own gate must still be narrowed to just-mine';

    perform pg_temp.become(v_staff2);
    select public._stream_blob_deliverable_to(v_staff2, v_blob) into v_deliver;
    assert v_deliver,
        'CASE D FAILED: identity-coincident admin call changed behaviour — a school admin '
        'reading their own gate must still receive full ''all''';

    raise notice 'PASS SB1: school narrowing evaluates the RECIPIENT principal (cases A-D)';
end $$;

rollback;
