-- 0135_purge_closed_accounts.test.sql
--
-- Transactional contract test for the account purge: the hard delete the 30-day close window
-- has always been described as preceding, and which had never been built.
--
-- DDL: supabase/migrations/0135_purge_closed_accounts.sql
-- Canonical functions: supabase/schema/functions/{purge_closed_accounts,arm_account_purge,
--                      disarm_account_purge}.sql
--
-- Run from the REPOSITORY ROOT against a throwaway/local database with the chain applied:
--
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0135_purge_closed_accounts.test.sql
--
-- WHAT THIS PINS DOWN, and each of these is a way the purge could be wrong that would not look
-- wrong:
--
--   A. The window is a window in both directions. 31 days is caught; 29 days is not; a NULL
--      closed_at is never touched by anything, ever.
--   B. A CO-GUARDED CHILD IS NOT COLLATERAL DAMAGE. They survive one guardian being purged and
--      go when the last one does. This is the decision the whole feature turns on.
--   C. The dry run deletes NOTHING while reporting exactly what an armed run would do, and
--      p_execute => true against a disarmed control RAISES rather than downgrading.
--   D. The standing withdrawal withhold still refuses after a purge. delete_person tombstones
--      it (AN18/SB3); a purge that reimplemented person deletion could easily lift it, and the
--      symptom would be a withdrawn child's photos re-delivering to other people's phones.
--   E. Each foreign-key decision behaves as decided, INCLUDING the one that was deliberately not
--      changed: stream_blob.uploaded_by must stay NO ACTION and NOT NULL, because a NULL
--      publisher makes fetch_stream_blob_ciphertext skip every receive gate.
--   F. Crypto-shred runs before the row delete, and a shred ALONE does not dissolve the FK --
--      the claim in 0135's header, executed here rather than asserted in prose.

begin;

\i supabase/migrations/0135_purge_closed_accounts.sql
\i supabase/schema/functions/purge_closed_accounts.sql
\i supabase/schema/functions/arm_account_purge.sql
\i supabase/schema/functions/disarm_account_purge.sql

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

create or replace function pg_temp.nobody() returns void
language sql as $$
    select set_config('request.jwt.claim.sub', '', true);
    select set_config('request.jwt.claims', '', true);
$$;

do $$
declare
    -- live accounts
    v_pub       uuid := gen_random_uuid();   -- publisher of the two subject blobs; never purged
    v_rec       uuid := gen_random_uuid();   -- recipient; the withhold is measured against them

    -- accounts under test
    v_old       uuid := gen_random_uuid();   -- closed 31 days ago -> purged
    v_co        uuid := gen_random_uuid();   -- co-guardian; closed 10 days ago, then 31
    v_recent    uuid := gen_random_uuid();   -- closed 29 days ago -> must survive
    v_live      uuid := gen_random_uuid();   -- closed_at NULL -> must never be touched

    -- people
    v_solo      uuid := gen_random_uuid();   -- guarded ONLY by v_old
    v_shared    uuid := gen_random_uuid();   -- guarded by v_old AND v_co
    v_livekid   uuid := gen_random_uuid();   -- guarded by v_live

    v_click     uuid := gen_random_uuid();
    v_gkv       uuid;

    v_blob_held uuid := gen_random_uuid();   -- of v_solo, published by v_pub, WITHHELD from v_rec
    v_blob_ok   uuid := gen_random_uuid();   -- of v_solo, published by v_pub, delivers to v_rec
    v_blob_own  uuid := gen_random_uuid();   -- published by v_old -> shredded then deleted

    v_org       uuid := gen_random_uuid();

    v_t0        timestamptz := now() - interval '90 days';
    v_t_pub     timestamptz := now() - interval '60 days';

    v_n         integer;
    v_pa        uuid;
    v_pd        integer;
    v_gr        integer;
    v_bs        integer;
    v_er        integer;
    v_cr        integer;
    v_ex        boolean;
    v_deliver   boolean;
    v_raised    boolean;
    v_accounts  integer;
    v_persons   integer;
    v_audits    integer;
    v_actor     uuid;
    v_aud       text;
    v_sales     uuid;
    v_deltype   char;
    v_notnull   boolean;
begin
    -- =====================================================================
    -- FIXTURE
    -- =====================================================================
    insert into auth.users (id, email) values
        (v_pub,    'a135-pub@test.local'),
        (v_rec,    'a135-rec@test.local'),
        (v_old,    'a135-old@test.local'),
        (v_co,     'a135-co@test.local'),
        (v_recent, 'a135-recent@test.local'),
        (v_live,   'a135-live@test.local');
    insert into public.account (id, auth_ref, closed_at) values
        (v_pub,    'a135-pub@test.local',    null),
        (v_rec,    'a135-rec@test.local',    null),
        (v_old,    'a135-old@test.local',    now() - interval '31 days'),
        (v_co,     'a135-co@test.local',     now() - interval '10 days'),
        (v_recent, 'a135-recent@test.local', now() - interval '29 days'),
        (v_live,   'a135-live@test.local',   null);

    insert into public.click (id, name, category, created_at)
        values (v_click, 'A135 Family Click', 'family', v_t0);
    insert into public.group_key_version (click_id, version)
        values (v_click, 1) returning id into v_gkv;
    insert into public.membership
        (account_id, click_id, can_capture, is_admin, state, receive_scope, admitted_at)
    values
        (v_pub, v_click, true,  true,  'active', 'all', v_t0),
        (v_rec, v_click, false, false, 'active', 'all', v_t0),
        (v_old, v_click, true,  false, 'active', 'all', v_t0),
        (v_co,  v_click, false, false, 'active', 'all', v_t0);

    insert into public.person (id, display_name) values
        (v_solo,    'A135 Solo Child'),
        (v_shared,  'A135 Shared Child'),
        (v_livekid, 'A135 Live Child');
    insert into public.guardianship (account_id, person_id, role) values
        (v_old,  v_solo,    'primary'),
        (v_old,  v_shared,  'primary'),
        (v_co,   v_shared,  'co'),
        (v_live, v_livekid, 'primary');

    -- Face data for all three children. The two that get deleted must lose it; the one that
    -- survives must keep it.
    insert into public.embedding (person_id, template_index, ciphertext, model_version) values
        (v_solo,    0, '\x00'::bytea, 'test'),
        (v_shared,  0, '\x00'::bytea, 'test'),
        (v_livekid, 0, '\x00'::bytea, 'test');
    insert into public.content_key_wrap
        (person_id, wrapped_under, group_key_version_id, wrapped_content_key) values
        (v_solo,    'group_key', v_gkv, '\x00'::bytea),
        (v_shared,  'group_key', v_gkv, '\x00'::bytea),
        (v_livekid, 'group_key', v_gkv, '\x00'::bytea);

    -- Two blobs of the solo child, published by a LIVE account, so they outlive the purge and
    -- the withhold can still be measured afterwards. blob_held predates the withdrawal.
    insert into public.stream_blob (
        id, click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext,
        consent_epoch, version, state, size_bytes
    ) values
        (v_blob_held, v_click, v_gkv, v_pub, v_t_pub, now() + interval '30 days',
         'stream/a135/held.bin', '\x01'::bytea, '\x01'::bytea, 0, 0, 'live', 1024),
        (v_blob_ok,   v_click, v_gkv, v_pub, v_t_pub, now() + interval '30 days',
         'stream/a135/ok.bin',   '\x01'::bytea, '\x01'::bytea, 5, 0, 'live', 1024),
        -- and one published by the account being purged
        (v_blob_own,  v_click, v_gkv, v_old, v_t_pub, now() + interval '30 days',
         'stream/a135/own.bin',  '\x01'::bytea, '\x01'::bytea, 0, 0, 'live', 2048);

    insert into public.stream_blob_subject (blob_id, person_id) values
        (v_blob_held, v_solo),
        (v_blob_ok,   v_solo);
    insert into public.distribution_revocation (person_id, click_id, revoked_epoch)
        values (v_solo, v_click, 1);

    -- Entitlements: the recipient's must survive; the purged account's must go by CASCADE.
    insert into public.stream_entitlement (account_id, status) values
        (v_rec, 'active'),
        (v_old, 'active');

    -- The purged account is also a salesperson with a book of money behind them.
    insert into public.organisation (id, name, billing_email)
        values (v_org, 'A135 School', 'a135-school@test.local');
    insert into public.salesperson (account_id, default_rate_percent) values (v_old, 10);
    insert into public.commission_accrual
        (organisation_id, salesperson_account_id, period_start, period_end,
         net_revenue, rate_percent, amount)
        values (v_org, v_old, date '2026-01-01', date '2026-01-31', 1000.00, 10.00, 100.00);
    insert into public.commission_payout
        (salesperson_account_id, period_covered, amount)
        values (v_old, daterange(date '2026-01-01', date '2026-02-01'), 100.00);

    select count(*) into v_accounts from public.account;
    select count(*) into v_persons  from public.person;
    select count(*) into v_audits   from public.audit_log;

    -- ---------------------------------------------------------------------
    -- PRE-CONDITION: the withhold is real before anything is purged. If this does not hold,
    -- assertion D below proves nothing.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_rec);
    select public._stream_blob_deliverable_to(v_rec, v_blob_held) into v_deliver;
    assert not v_deliver,
        'FIXTURE INVALID: blob_held should be WITHHELD from the recipient before the purge';
    select public._stream_blob_deliverable_to(v_rec, v_blob_ok) into v_deliver;
    assert v_deliver,
        'FIXTURE INVALID: blob_ok should DELIVER to the recipient before the purge';
    perform pg_temp.nobody();

    -- =====================================================================
    -- (1) THE DRY RUN. Reports one account and deletes nothing.
    -- =====================================================================
    select count(*) into v_n from public.purge_closed_accounts(false);
    assert v_n = 1,
        'A135 FAILED: the dry run selected ' || v_n || ' account(s); exactly one (closed 31 days '
        'ago) is past the window. 29 days and NULL must not be selected.';

    select purged_account, persons_deleted, guardianships_released, blobs_shredded,
           entitlements_removed, commission_rows_orphaned, executed
      into v_pa, v_pd, v_gr, v_bs, v_er, v_cr, v_ex
      from public.purge_closed_accounts(false);

    assert v_pa = v_old,
        'A135 FAILED: the dry run named the wrong account';
    assert v_pd = 1,
        'A135 FAILED: the dry run should report ONE person deleted (the solo child); reported ' || v_pd;
    assert v_gr = 1,
        'A135 FAILED: the dry run should report ONE guardianship released (the shared child, who '
        'survives); reported ' || v_gr;
    assert v_bs = 1,
        'A135 FAILED: the dry run should report ONE blob to shred; reported ' || v_bs;
    assert v_er = 1,
        'A135 FAILED: the dry run should report ONE entitlement removed; reported ' || v_er;
    assert v_cr = 2,
        'A135 FAILED: the dry run should report TWO commission rows orphaned (one accrual, one '
        'payout); reported ' || v_cr;
    assert v_ex = false,
        'A135 FAILED: the dry run reported executed = true';

    -- NOTHING moved.
    assert (select count(*) from public.account)     = v_accounts,
        'A135 FAILED: the DRY RUN deleted an account';
    assert (select count(*) from public.person)      = v_persons,
        'A135 FAILED: the DRY RUN deleted a person';
    assert (select count(*) from public.audit_log)   = v_audits,
        'A135 FAILED: the DRY RUN wrote an audit row; a run that purges nothing records nothing';
    assert (select count(*) from public.stream_blob where uploaded_by = v_old) = 1,
        'A135 FAILED: the DRY RUN removed a blob';
    assert (select count(*) from public.stream_blob where id = v_blob_own and state = 'live') = 1,
        'A135 FAILED: the DRY RUN shredded a blob';
    assert (select count(*) from public.embedding where person_id = v_solo) = 1,
        'A135 FAILED: the DRY RUN removed a face vector';

    -- =====================================================================
    -- (2) p_execute => true WHILE DISARMED RAISES. It never downgrades to a dry run.
    -- =====================================================================
    v_raised := false;
    begin
        select count(*) into v_n from public.purge_closed_accounts(true);
    exception when others then
        v_raised := true;
    end;
    assert v_raised,
        'A135 FAILED: purge_closed_accounts(true) ran while DISARMED. It must raise, not quietly '
        'downgrade -- a caller who asked to delete and was silently ignored will ask again.';
    assert (select count(*) from public.account) = v_accounts,
        'A135 FAILED: the disarmed execute attempt still deleted something';

    -- =====================================================================
    -- (3) ARMING IS DELIBERATE: the exact phrase, and a written reason.
    -- =====================================================================
    v_raised := false;
    begin
        perform public.arm_account_purge('purge closed accounts permanently', 'lowercase');
    exception when others then
        v_raised := true;
    end;
    assert v_raised,
        'A135 FAILED: arm_account_purge accepted a confirmation phrase that was not an exact match';

    v_raised := false;
    begin
        perform public.arm_account_purge('PURGE CLOSED ACCOUNTS PERMANENTLY', '   ');
    exception when others then
        v_raised := true;
    end;
    assert v_raised,
        'A135 FAILED: arm_account_purge accepted a blank reason';

    assert (select armed_until from public.account_purge_control where id) is null,
        'A135 FAILED: a REFUSED arming still armed the control';

    -- =====================================================================
    -- (4) THE ARMED RUN.
    -- =====================================================================
    perform public.arm_account_purge(
        'PURGE CLOSED ACCOUNTS PERMANENTLY',
        'A135 contract test: proving the purge does what it reports');

    select count(*) into v_n from public.purge_closed_accounts(true);
    assert v_n = 1,
        'A135 FAILED: the armed run purged ' || v_n || ' account(s); expected exactly one';

    -- (4a) The account is erased at the auth layer, which is where the email lives.
    assert (select count(*) from auth.users     where id = v_old) = 0,
        'A135 FAILED: the auth.users row survived the purge -- the email was not erased';
    assert (select count(*) from public.account where id = v_old) = 0,
        'A135 FAILED: public.account survived the auth.users delete; the 0012 cascade did not fire';

    -- (4b) THE FACE DATA. The solo child is gone, root and branch.
    assert (select count(*) from public.person          where id = v_solo)        = 0,
        'A135 FAILED: the solo child survived the purge of their only guardian -- this is the '
        'exact gap the feature exists to close (the auth cascade cannot reach person)';
    assert (select count(*) from public.embedding       where person_id = v_solo) = 0,
        'A135 FAILED: the solo child''s FACE VECTOR survived the purge';
    assert (select count(*) from public.content_key_wrap where person_id = v_solo) = 0,
        'A135 FAILED: the solo child''s content-key wrap survived, so the biometric is still openable';

    -- (4c) THE CO-GUARDED CHILD IS NOT COLLATERAL DAMAGE.
    assert (select count(*) from public.person    where id = v_shared) = 1,
        'A135 FAILED: the CO-GUARDED child was deleted when only ONE of their two guardians was '
        'purged. Their other guardian still guards them.';
    assert (select count(*) from public.embedding where person_id = v_shared) = 1,
        'A135 FAILED: the co-guarded child lost their face vector while still guarded';
    assert (select count(*) from public.guardianship where person_id = v_shared) = 1,
        'A135 FAILED: the co-guarded child should have exactly one guardianship left (the survivor)';
    assert (select count(*) from public.guardianship where person_id = v_shared and account_id = v_co) = 1,
        'A135 FAILED: the surviving guardianship is not the co-guardian''s';

    -- (4d) The untouched accounts are untouched.
    assert (select count(*) from public.account where id = v_recent) = 1,
        'A135 FAILED: an account closed 29 days ago was purged -- inside the window';
    assert (select count(*) from public.account where id = v_live)   = 1,
        'A135 FAILED: an account with closed_at NULL was purged';
    assert (select closed_at from public.account where id = v_live) is null,
        'A135 FAILED: the purge modified a live account''s closed_at';
    assert (select count(*) from public.person where id = v_livekid) = 1,
        'A135 FAILED: a live account''s child was deleted';

    -- (4e) The purged account's blobs: crypto-shredded, then the rows deleted, and the R2 byte
    --      delete still queued afterwards.
    assert (select count(*) from public.stream_blob where id = v_blob_own) = 0,
        'A135 FAILED: the purged account''s blob row survived, so the FK would have blocked the '
        'erasure. It must be shredded and then DELETED.';
    assert (select count(*) from public.stream_blob_r2_deletion
             where storage_path = 'stream/a135/own.bin') = 1,
        'A135 FAILED: the blob''s R2 object was never enqueued for deletion -- the purge deleted '
        'the row without crypto-shredding first, which strands the ciphertext bytes on R2';

    -- (4f) The FK decisions, measured by outcome.
    assert (select count(*) from public.stream_entitlement where account_id = v_old) = 0,
        'A135 FAILED: the purged account''s stream_entitlement survived; the FK is meant to CASCADE';
    assert (select count(*) from public.stream_entitlement where account_id = v_rec) = 1,
        'A135 FAILED: the purge removed an unrelated account''s entitlement';

    assert (select count(*) from public.commission_accrual) = 1,
        'A135 FAILED: an account purge DESTROYED a commission accrual. The ledger is a book and '
        'books are kept; the FK is SET NULL, never CASCADE.';
    select salesperson_account_id into v_sales from public.commission_accrual;
    assert v_sales is null,
        'A135 FAILED: the commission accrual still names the purged salesperson';
    assert (select count(*) from public.commission_payout) = 1,
        'A135 FAILED: an account purge DESTROYED a commission payout';
    select salesperson_account_id into v_sales from public.commission_payout;
    assert v_sales is null,
        'A135 FAILED: the commission payout still names the purged salesperson';

    -- (4g) ONE audit row, operator audience, no actor (the operator ran it, not the account).
    select count(*) into v_n from public.audit_log where action = 'account.purged';
    assert v_n = 1,
        'A135 FAILED: expected exactly one account.purged audit row, found ' || v_n;
    select actor_id, audience::text into v_actor, v_aud
      from public.audit_log where action = 'account.purged';
    assert v_aud = 'operator',
        'A135 FAILED: the purge audit row is audience ' || v_aud || ', not operator';
    assert v_actor is null,
        'A135 FAILED: the purge audit row names an actor. The JWT claim borrowed for delete_person '
        'was still set when the row was written, so the purge is recorded as the erased account''s '
        'own act.';
    assert (select target_id from public.audit_log where action = 'account.purged') = v_old,
        'A135 FAILED: the purge audit row does not name the purged account';

    -- =====================================================================
    -- (5) THE WITHDRAWAL WITHHOLD STILL REFUSES AFTER THE PURGE.
    --     delete_person tombstones it; a purge that reimplemented deletion could lift it, and
    --     the symptom is a withdrawn child's photos re-delivering to other people's phones.
    -- =====================================================================
    perform pg_temp.become(v_rec);
    select public._stream_blob_deliverable_to(v_rec, v_blob_held) into v_deliver;
    assert not v_deliver,
        'A135 FAILED: a withdrawn child''s WITHHELD photo became deliverable after their guardian''s '
        'account was purged. The purge lifted a standing withdrawal -- the strongest consent action '
        'producing the weakest distribution outcome (AN18/SB3).';
    select public._stream_blob_deliverable_to(v_rec, v_blob_ok) into v_deliver;
    assert v_deliver,
        'A135 FAILED: the purge OVER-withheld -- a blob that was deliverable before the purge is '
        'not deliverable after it';
    perform pg_temp.nobody();

    -- =====================================================================
    -- (6) AND THE CHILD GOES WHEN THE LAST GUARDIAN DOES.
    -- =====================================================================
    update public.account set closed_at = now() - interval '31 days' where id = v_co;

    select count(*) into v_n from public.purge_closed_accounts(true);
    assert v_n = 1,
        'A135 FAILED: the second run purged ' || v_n || ' account(s); expected the co-guardian only';
    assert (select count(*) from public.account where id = v_co) = 0,
        'A135 FAILED: the co-guardian was not purged on the second run';
    assert (select count(*) from public.person where id = v_shared) = 0,
        'A135 FAILED: the shared child survived the purge of their LAST guardian. A person goes '
        'when their last guardianship goes; nobody is left guarding this one.';
    assert (select count(*) from public.embedding where person_id = v_shared) = 0,
        'A135 FAILED: the shared child''s face vector survived the purge of their last guardian';

    -- Still nobody else.
    assert (select count(*) from public.account where id in (v_pub, v_rec, v_recent, v_live)) = 4,
        'A135 FAILED: the second run took an account it had no business taking';

    -- =====================================================================
    -- (7) DISARMING PUTS IT BACK.
    -- =====================================================================
    perform public.disarm_account_purge();
    assert (select armed_until from public.account_purge_control where id) is null,
        'A135 FAILED: disarm_account_purge left the control armed';

    v_raised := false;
    begin
        select count(*) into v_n from public.purge_closed_accounts(true);
    exception when others then
        v_raised := true;
    end;
    assert v_raised,
        'A135 FAILED: the purge still executed after being disarmed';

    raise notice 'PASS A135: the purge reaches the face data (solo child gone, co-guarded child '
                 'survives one guardian and goes with the last), the window holds in both '
                 'directions, the dry run deletes nothing, the withdrawal withhold still refuses, '
                 'and every FK decision behaved as decided';
end $$;

-- =====================================================================
-- (8) THE TWO CLAIMS THAT ARE ABOUT WHAT WAS DELIBERATELY *NOT* CHANGED.
--
-- These are catalogue assertions rather than behaviour assertions, on purpose. A future change
-- that relaxes stream_blob.uploaded_by to SET NULL would not fail any test above -- the purge
-- would keep working -- while silently reopening the delivery gate for every blob whose
-- publisher had been erased. The constraint IS the decision, so the constraint is what is pinned.
-- =====================================================================
do $$
declare
    v_deltype char;
    v_notnull boolean;
begin
    select con.confdeltype, a.attnotnull
      into v_deltype, v_notnull
      from pg_constraint con
      join pg_class     rel on rel.oid = con.conrelid
      join pg_namespace nsp on nsp.oid = rel.relnamespace
      join pg_attribute a   on a.attrelid = con.conrelid and a.attnum = con.conkey[1]
     where nsp.nspname = 'public'
       and rel.relname = 'stream_blob'
       and con.conname = 'stream_blob_uploaded_by_fkey';

    assert v_deltype = 'a',
        'A135 FAILED: stream_blob_uploaded_by_fkey is no longer NO ACTION. SET NULL is a proved '
        'privacy regression -- a NULL publisher makes fetch_stream_blob_ciphertext''s `not v_is_own` '
        'NULL, skipping receive-scope narrowing, entitlement, the Flow meter AND the standing '
        'withdrawal withhold before returning the ciphertext. CASCADE strands the R2 bytes, which '
        'only _shred_blob_object ever enqueues. The purge shreds and deletes these rows itself.';
    assert v_notnull,
        'A135 FAILED: stream_blob.uploaded_by lost NOT NULL. The column being NOT NULL is what '
        'stops the three-valued-logic hole in the delivery gate from being reachable at all.';

    select con.confdeltype into v_deltype
      from pg_constraint con
      join pg_class     rel on rel.oid = con.conrelid
      join pg_namespace nsp on nsp.oid = rel.relnamespace
     where nsp.nspname = 'public'
       and rel.relname = 'stream_entitlement'
       and con.conname = 'stream_entitlement_account_id_fkey';
    assert v_deltype = 'c',
        'A135 FAILED: stream_entitlement.account_id is not ON DELETE CASCADE';

    select con.confdeltype into v_deltype
      from pg_constraint con
      join pg_class     rel on rel.oid = con.conrelid
      join pg_namespace nsp on nsp.oid = rel.relnamespace
     where nsp.nspname = 'public'
       and rel.relname = 'commission_accrual'
       and con.conname = 'commission_accrual_salesperson_account_id_fkey';
    assert v_deltype = 'n',
        'A135 FAILED: commission_accrual.salesperson_account_id is not ON DELETE SET NULL';

    select con.confdeltype into v_deltype
      from pg_constraint con
      join pg_class     rel on rel.oid = con.conrelid
      join pg_namespace nsp on nsp.oid = rel.relnamespace
     where nsp.nspname = 'public'
       and rel.relname = 'commission_payout'
       and con.conname = 'commission_payout_salesperson_account_id_fkey';
    assert v_deltype = 'n',
        'A135 FAILED: commission_payout.salesperson_account_id is not ON DELETE SET NULL';

    raise notice 'PASS A135 constraints: uploaded_by is still NO ACTION + NOT NULL; entitlement '
                 'CASCADEs; both commission FKs SET NULL';
end $$;

-- =====================================================================
-- (9) A SHRED ALONE DOES NOT DISSOLVE THE BLOCKER.
--
-- 0135's header says so, and this is the execution behind the sentence. It matters because
-- "crypto-shred the departing account's blobs" reads like it would also clear the FK, and if it
-- did, the explicit DELETE in the purge would look like dead code to the next person.
-- =====================================================================
do $$
declare
    v_a     uuid := gen_random_uuid();
    v_click uuid := gen_random_uuid();
    v_gkv   uuid;
    v_blob  uuid := gen_random_uuid();
    v_blocked boolean := false;
begin
    insert into auth.users (id, email) values (v_a, 'a135-shred@test.local');
    insert into public.account (id, auth_ref) values (v_a, 'a135-shred@test.local');
    insert into public.click (id, name, category) values (v_click, 'A135 Shred Click', 'family');
    insert into public.group_key_version (click_id, version) values (v_click, 1) returning id into v_gkv;
    insert into public.membership
        (account_id, click_id, can_capture, is_admin, state, receive_scope, admitted_at)
        values (v_a, v_click, true, true, 'active', 'all', now() - interval '1 day');
    insert into public.stream_blob (
        id, click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext, consent_epoch, version, state, size_bytes)
        values (v_blob, v_click, v_gkv, v_a, now(), now() + interval '30 days',
                'stream/a135/shredonly.bin', '\x01'::bytea, '\x01'::bytea, 0, 0, 'live', 1024);

    perform public._shred_blob_object(v_blob);

    assert (select count(*) from public.stream_blob where id = v_blob) = 1,
        'A135 FAILED: _shred_blob_object deleted the row. The husk is what the delivery path reads '
        'to refuse a shredded blob at clause 4.';
    assert (select wrapped_blob_key from public.stream_blob where id = v_blob) is null,
        'A135 FAILED: the shred did not discard the wrap';

    begin
        delete from auth.users where id = v_a;
    exception when foreign_key_violation then
        v_blocked := true;
    end;
    assert v_blocked,
        'A135 FAILED: the auth.users delete SUCCEEDED after a shred alone. If that is now true, '
        '0135''s header is wrong and the explicit stream_blob DELETE in purge_closed_accounts '
        'reads as dead code to the next person who touches it.';

    raise notice 'PASS A135 shred: a crypto-shred leaves the row and stream_blob_uploaded_by_fkey '
                 'still refuses the erasure; the purge''s explicit DELETE is what clears it';
end $$;

rollback;
