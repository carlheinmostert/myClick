-- 0094_delete_person_tombstones_revocation.test.sql
--
-- Transactional contract test for AN18/SB3: delete_person must TOMBSTONE the distribution
-- withhold, never lift it. Canonical function: supabase/schema/functions/delete_person.sql;
-- DDL: supabase/migrations/0094_tombstone_distribution_revocations_on_delete_person.sql.
--
-- THE DEFECT THIS PINS DOWN. delete_person used to DELETE the distribution_revocation and
-- stream_blob_subject rows that clause 5 of _stream_blob_deliverable_to reads to withhold a
-- blob. A guardian could withdraw a child (a forward-only revocation that stops delivery of the
-- child's live photos) and then delete the child; the delete wiped both rows, clause 5 found
-- nothing, and every previously-withheld photo RE-DELIVERED to all-scope members. The fix
-- retains + tombstones those rows so the withhold survives the delete, while the biometrics and
-- the person row are still purged (ADR-0023).
--
-- Run from the REPOSITORY ROOT against a throwaway/local database with migrations applied:
--
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0094_delete_person_tombstones_revocation.test.sql
--
-- TEST-RIG CHOICES (mirroring _stream_blob_deliverable_to_recipient_principal.test.sql):
--   1. The migration DDL and the canonical function are applied INSIDE this transaction (both
--      idempotent), so the test asserts the canonical text regardless of what body/columns the
--      harness built from the migration chain; the closing ROLLBACK restores the prior state.
--   2. Explicit timestamps (never bare now()) so clause 6 (the join window) stays out of the way.

begin;

\i supabase/migrations/0094_tombstone_distribution_revocations_on_delete_person.sql
\i supabase/schema/functions/delete_person.sql

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_guardian   uuid := gen_random_uuid();  -- guards + deletes the child; also the uploader
    v_recipient  uuid := gen_random_uuid();   -- active member, scope 'all', admitted before publish
    v_child      uuid := gen_random_uuid();   -- the subject; withdrawn then deleted
    v_click      uuid := gen_random_uuid();
    v_gkv        uuid;
    v_blob_held  uuid := gen_random_uuid();   -- WITHHELD (consent_epoch 0 < revoked_epoch 1)
    v_blob_ok    uuid := gen_random_uuid();   -- NOT withheld (consent_epoch 5 >= revoked_epoch 1)

    v_t0         timestamptz := now() - interval '10 days';
    v_t_pub      timestamptz := now() - interval '5 days';

    v_deliver    boolean;
    v_rows       integer;
    v_stamped    integer;
begin
    -- ---------------------------------------------------------------
    -- Fixture: a symmetric (family) Click; the recipient would receive the blob but for the
    -- withhold. Family category so the asymmetric school narrowing is not in play — clause 5
    -- (the withhold) is the only thing that can hold the blob back.
    -- ---------------------------------------------------------------
    insert into auth.users (id, email) values
        (v_guardian,  'an18-guardian@test.local'),
        (v_recipient, 'an18-recipient@test.local');
    insert into public.account (id, auth_ref) values
        (v_guardian,  'an18-guardian@test.local'),
        (v_recipient, 'an18-recipient@test.local');

    insert into public.click (id, name, category, created_at)
    values (v_click, 'AN18 Family Click', 'family', v_t0);

    insert into public.group_key_version (click_id, version)
    values (v_click, 1) returning id into v_gkv;

    insert into public.membership
        (account_id, click_id, can_capture, is_admin, state, receive_scope, admitted_at)
    values
        (v_guardian,  v_click, true,  false, 'active', 'all', v_t0),
        (v_recipient, v_click, false, false, 'active', 'all', v_t0);

    insert into public.person (id, display_name) values (v_child, 'AN18 Child');
    insert into public.guardianship (account_id, person_id, role)
        values (v_guardian, v_child, 'primary');

    -- The child's biometric footprint (must be PURGED by the delete).
    insert into public.embedding (person_id, template_index, ciphertext, model_version)
        values (v_child, 0, '\x00'::bytea, 'test');
    insert into public.content_key_wrap
        (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
        values (v_child, 'group_key', v_gkv, '\x00'::bytea);

    -- Two blobs of the child. The held one predates the revocation; the ok one is after it.
    insert into public.stream_blob (
        id, click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext,
        consent_epoch, version, state, size_bytes
    ) values
        (v_blob_held, v_click, v_gkv, v_guardian, v_t_pub, now() + interval '30 days',
         'stream/test/an18-held.bin', '\x00'::bytea, '\x00'::bytea, 0, 0, 'live', 1024),
        (v_blob_ok,   v_click, v_gkv, v_guardian, v_t_pub, now() + interval '30 days',
         'stream/test/an18-ok.bin',   '\x00'::bytea, '\x00'::bytea, 5, 0, 'live', 1024);

    insert into public.stream_blob_subject (blob_id, person_id) values
        (v_blob_held, v_child),
        (v_blob_ok,   v_child);

    -- The withdrawal: the child's forward-only distribution-revoked marker at epoch 1.
    insert into public.distribution_revocation (person_id, click_id, revoked_epoch)
        values (v_child, v_click, 1);

    -- ---------------------------------------------------------------
    -- PRE-DELETE sanity: the held blob is withheld from the recipient (clause 5), the ok blob
    -- is not. If these two do not hold, the fixture is wrong and the post-delete asserts prove
    -- nothing.
    -- ---------------------------------------------------------------
    perform pg_temp.become(v_recipient);
    select public._stream_blob_deliverable_to(v_recipient, v_blob_held) into v_deliver;
    assert not v_deliver,
        'PRE-DELETE FIXTURE INVALID: the held blob should be WITHHELD from the recipient (clause 5)';
    select public._stream_blob_deliverable_to(v_recipient, v_blob_ok) into v_deliver;
    assert v_deliver,
        'PRE-DELETE FIXTURE INVALID: the ok blob (consent_epoch 5 >= revoked_epoch 1) should DELIVER';

    -- ---------------------------------------------------------------
    -- THE DELETE. The guardian deletes the child.
    -- ---------------------------------------------------------------
    perform pg_temp.become(v_guardian);
    perform public.delete_person(v_child);

    -- ===============================================================
    -- ASSERTIONS
    -- ===============================================================

    -- (1) THE CORE INVARIANT: the previously-withheld blob is STILL undeliverable to the same
    --     recipient. The withhold survived the delete as a tombstone. Pre-fix this returned TRUE.
    perform pg_temp.become(v_recipient);
    select public._stream_blob_deliverable_to(v_recipient, v_blob_held) into v_deliver;
    assert not v_deliver,
        'AN18 FAILED: a withdrawn-then-deleted child''s WITHHELD photo RE-DELIVERED to an '
        'all-scope member after delete_person — the tombstone did not hold (the delete lifted '
        'the withhold, the exact re-delivery bug AN18/SB3 fixes)';

    -- (2) The delete did not OVER-withhold: the non-withheld blob still delivers.
    select public._stream_blob_deliverable_to(v_recipient, v_blob_ok) into v_deliver;
    assert v_deliver,
        'AN18 FAILED: the non-withheld blob stopped delivering after delete_person — delete '
        'must not globally break delivery, only preserve the pre-existing withhold';

    -- (3) The distribution_revocation row SURVIVED and is tombstoned.
    select count(*) into v_rows
      from public.distribution_revocation where person_id = v_child;
    assert v_rows = 1,
        'AN18 FAILED: the distribution_revocation row was destroyed by delete_person (expected '
        '1 retained tombstone, got ' || v_rows || ') — the withhold marker must survive';
    select count(*) into v_stamped
      from public.distribution_revocation where person_id = v_child and person_deleted_at is not null;
    assert v_stamped = 1,
        'AN18 FAILED: the retained distribution_revocation row was not stamped person_deleted_at';

    -- (4) Both stream_blob_subject rows SURVIVED and are tombstoned.
    select count(*) into v_rows
      from public.stream_blob_subject where person_id = v_child;
    assert v_rows = 2,
        'AN18 FAILED: stream_blob_subject rows were destroyed (expected 2 retained, got '
        || v_rows || ') — clause 5 needs the subject link to keep matching the withheld blob';
    select count(*) into v_stamped
      from public.stream_blob_subject where person_id = v_child and person_deleted_at is not null;
    assert v_stamped = 2,
        'AN18 FAILED: retained stream_blob_subject rows were not stamped person_deleted_at';

    -- (5) Biometrics PURGED (ADR-0023 preserved): embedding + content_key_wrap gone.
    select count(*) into v_rows from public.embedding where person_id = v_child;
    assert v_rows = 0,
        'AN18 FAILED: the child''s embedding survived delete_person — biometrics must be purged';
    select count(*) into v_rows from public.content_key_wrap where person_id = v_child;
    assert v_rows = 0,
        'AN18 FAILED: the child''s content_key_wrap survived — the biometric must be unrecoverable';

    -- (6) Governance purged + the person row itself is GONE (heal cannot resurrect).
    select count(*) into v_rows from public.guardianship where person_id = v_child;
    assert v_rows = 0,
        'AN18 FAILED: guardianship survived delete_person — ADR-0023 purge incomplete';
    select count(*) into v_rows from public.person where id = v_child;
    assert v_rows = 0,
        'AN18 FAILED: the person row survived delete_person — the reinstall heal could resurrect it';

    raise notice 'PASS AN18/SB3: delete_person tombstones the withhold (held blob stays withheld), '
                 'purges biometrics, and removes the person row';
end $$;

rollback;
