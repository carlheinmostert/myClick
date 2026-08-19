-- public.purge_closed_accounts
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.
-- DDL for this feature lives in supabase/migrations/0135_purge_closed_accounts.sql.

-- ---------------------------------------------------------------------------
-- purge_closed_accounts(p_execute) -> one row per account the window has caught
--
-- THE HARD DELETE THE 30-DAY WINDOW HAS ALWAYS PRECEDED. close_account() stamps closed_at
-- and clears the holder's Organisation contact address; from 0006 until now, nothing has
-- ever removed anything else, then or later. This is that job, and it SHIPS DISARMED.
--
-- ---------------------------------------------------------------------------
-- WHAT IT DELETES, IN THE ORDER IT MATTERS
-- ---------------------------------------------------------------------------
-- 1. PEOPLE THE ACCOUNT WAS THE LAST GUARDIAN OF. This is the whole reason the function
--    exists. public.person has no account_id and no FK to public.account -- the only edge is
--    the guardianship join table, and embedding, optin and content_key_wrap hang off the
--    PERSON. So the auth.users cascade severs the account's link to the child and leaves the
--    child and the child's face vector standing forever. Measured, not read: delete the
--    auth.users row and person and embedding both survive.
--
--    Carl's decision, 2026-08-18: a person goes when the purge removes their LAST
--    guardianship. A co-guarded child survives one guardian leaving, because their other
--    guardian still guards them and their opt-ins are still live.
--
--    IT CALLS public.delete_person AND DOES NOT REIMPLEMENT IT. delete_person already
--    purges the seven biometric and governance tables and TOMBSTONES the two distribution
--    withhold tables (AN18/SB3) so a withdrawn-then-deleted child's photos never re-deliver.
--    A second deletion path here would be a second chance to get that wrong.
--
--    delete_person is guardian-gated on auth.uid(), so the purge has to present a principal,
--    and the only honest principal is the departing account -- they are the guardian, and the
--    deletion is the consequence of their own close. The claim is set transaction-locally,
--    restored immediately after the person loop, and never held across the audit write, so
--    the audit row records the operator (a null actor) and not the person being erased.
--
-- 2. THE ACCOUNT'S OWN PUBLISHED BLOBS, CRYPTO-SHREDDED AND THEN DELETED. _shred_blob_object
--    discards the wrap (the instant the ciphertext becomes unrecoverable), destroys the
--    outbox's second copy, and enqueues the R2 object for the byte-delete drain. The
--    stream_blob ROW survives a shred by design, so the shred does NOT dissolve
--    stream_blob_uploaded_by_fkey -- measured: after a shred the auth.users delete still
--    fails with "violates foreign key constraint stream_blob_uploaded_by_fkey". The explicit
--    DELETE below is what clears it, and the stream_blob_r2_deletion row survives that delete
--    (it carries no FK to stream_blob), so the queued byte delete is not lost with the row.
--
--    The constraint stays NO ACTION deliberately. SET NULL is a proved privacy regression
--    (a NULL publisher makes fetch_stream_blob_ciphertext's `not v_is_own` NULL and skips
--    every receive gate including the standing withdrawal withhold) and CASCADE would strand
--    the R2 bytes. See 0135's header.
--
-- 3. THE auth.users ROW, WHICH IS THE ERASURE ITSELF. It holds the email, and ON DELETE
--    CASCADE takes public.account and everything hanging off it -- membership, guardianship,
--    licence, group_key_wrap, push_token, stream_entitlement (CASCADE since 0135) and the
--    rest. Migration 0012 has always said the auth delete IS the erasure path; what 0012 got
--    wrong is how far it reaches, which is why step 1 exists.
--
--    Measured on a clone of the full chain: a SECURITY DEFINER function owned by postgres
--    CAN execute it. postgres is not a superuser here, but auth.users carries a direct
--    supabase_auth_admin grant to postgres that includes DELETE. That is a platform grant
--    this function has no control over, so it is ASSERTED on every run -- dry runs included,
--    which is the point: a dry run that cannot prove the delete would be permitted has not
--    told you what would happen.
--
-- ---------------------------------------------------------------------------
-- WHY IT DELETES NOTHING AS SHIPPED
-- ---------------------------------------------------------------------------
-- Carl's fourth decision, 2026-08-18: dry-run only, and no refusal threshold. Zero accounts
-- have ever been closed -- close_account has never been called and ApiClient.closeAccount()
-- has no callers -- so there is no data shape to derive a "refuse above N accounts" number
-- from, and a guessed number presented as a measured safety limit reads like evidence and is
-- not.
--
-- TWO INDEPENDENT TEETH, NEITHER SUFFICIENT ALONE:
--   * the caller must pass p_execute => true (the default is false), and
--   * public.account_purge_control must be ARMED, which expires after an hour and takes an
--     exact confirmation phrase plus a written reason to set.
-- p_execute => true against a disarmed control RAISES. It never quietly downgrades to a dry
-- run, because a caller who asked to delete and was silently ignored will ask again.
--
-- NOTHING SCHEDULES THIS. No pg_cron entry is created for it and that is deliberate, not
-- forgotten: pg_cron discards a function's return value, so a scheduled dry run would produce
-- no report, write no row, and prove nothing except that the job did not raise -- daily,
-- forever. Installing the schedule belongs with arming it for real.
--
-- AND THERE IS STILL NO WAY TO UNDO A CLOSE. Nothing anywhere clears account.closed_at.
-- Until this function is armed that costs nothing, because a mistaken close is a locked-out
-- account and nothing worse; the moment it is armed, the 30-day window becomes the only thing
-- between a mistaken or coerced close and the irreversible deletion of a child's face data.
-- The full enumeration -- including the one part of a close that no restore path could reverse
-- -- is in the header of arm_account_purge, which is the function a human has to read before
-- any of this can delete anything.
--
-- ---------------------------------------------------------------------------
-- FAIL LOUD, EVERYWHERE
-- ---------------------------------------------------------------------------
-- Nothing here is wrapped in an exception handler and nothing is swallowed. The window
-- predicate is RE-ASSERTED per account against a freshly re-read, row-locked account row
-- rather than trusted from the cursor -- an account whose closed_at is null must never be
-- touched, and "the WHERE clause said so" is not a proof that survives someone editing the
-- WHERE clause. Both post-conditions are asserted too: after step 1 no person may be left
-- guarded by this account alone, and after step 2 no blob may be left pointing at it.
-- ---------------------------------------------------------------------------
create or replace function public.purge_closed_accounts(p_execute boolean default false)
returns table (
    purged_account           uuid,
    account_closed_at        timestamptz,
    persons_deleted          integer,
    guardianships_released   integer,
    blobs_shredded           integer,
    entitlements_removed     integer,
    commission_rows_orphaned integer,
    executed                 boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    -- PROTOCOL.md 9.5: "data is soft-deleted for 30 days and then hard-deleted". Deliberately
    -- a constant and not a parameter: a caller able to shorten the window could erase inside
    -- the grace period, which is the one thing the window exists to prevent.
    c_window     constant interval := interval '30 days';

    v_armed      timestamptz;
    v_reason     text;
    v_claims     text;
    v_claim_sub  text;
    v_acct       record;
    v_closed     timestamptz;
    v_person     uuid;
    v_blob       uuid;
    v_persons    integer;
    v_released   integer;
    v_blobs      integer;
    v_ents       integer;
    v_comm       integer;
    v_left       integer;
begin
    if p_execute is null then
        raise exception
            'purge_closed_accounts: p_execute is null. Pass false for a dry run or true to purge; this function does not guess.';
    end if;

    -- The privilege the erasure depends on, proved before anything is reported or destroyed.
    -- Asserted on dry runs too: a dry run whose hard delete would be refused has told you
    -- nothing about what an armed run would do.
    if not pg_catalog.has_table_privilege(current_user, 'auth.users', 'DELETE') then
        raise exception
            'purge_closed_accounts: % cannot DELETE from auth.users, so the erasure path does not exist. The account purge depends on a supabase_auth_admin grant to this role (migration 0012); restore it before running this.',
            current_user;
    end if;

    if p_execute then
        select c.armed_until, c.armed_reason
          into v_armed, v_reason
          from public.account_purge_control c
         where c.id
           for update;

        if v_armed is null or v_armed <= pg_catalog.now() then
            raise exception
                'purge_closed_accounts: p_execute => true but the purge is NOT ARMED (armed_until = %). It ships disarmed and every arming expires. Call public.arm_account_purge(<confirmation phrase>, <reason>) first, deliberately, and understand that this deletes children''s face data irreversibly.',
                coalesce(v_armed::text, 'null');
        end if;
    end if;

    for v_acct in
        select a.id
          from public.account a
         where a.closed_at is not null
           and a.closed_at <= pg_catalog.now() - c_window
         order by a.id
           for update
    loop
        -- ASSERT the window rather than trust the cursor's WHERE clause. Re-read under the
        -- row lock taken above, so this sees what is true now and not what was true when the
        -- scan started.
        select a.closed_at into v_closed
          from public.account a
         where a.id = v_acct.id;

        if not found then
            raise exception
                'purge_closed_accounts: account % vanished between selection and purge. Refusing to continue.',
                v_acct.id;
        end if;
        if v_closed is null then
            raise exception
                'purge_closed_accounts: account % has closed_at = null and must never be touched. The selection is wrong.',
                v_acct.id;
        end if;
        if v_closed > pg_catalog.now() - c_window then
            raise exception
                'purge_closed_accounts: account % closed at % which is inside the 30-day window. Refusing.',
                v_acct.id, v_closed;
        end if;

        -- ---------------------------------------------------------------
        -- What this account amounts to. Counted the same way on a dry run and on a real one,
        -- so the report a dry run prints is the report the armed run would produce.
        -- ---------------------------------------------------------------
        select count(*)
          into v_persons
          from public.guardianship g
         where g.account_id = v_acct.id
           and not exists (
               select 1 from public.guardianship g2
                where g2.person_id = g.person_id
                  and g2.account_id <> v_acct.id);

        select count(*) into v_released
          from public.guardianship g
         where g.account_id = v_acct.id
           and exists (
               select 1 from public.guardianship g2
                where g2.person_id = g.person_id
                  and g2.account_id <> v_acct.id);

        select count(*) into v_blobs
          from public.stream_blob sb where sb.uploaded_by = v_acct.id;

        select count(*) into v_ents
          from public.stream_entitlement se where se.account_id = v_acct.id;

        select (select count(*) from public.commission_accrual ca
                 where ca.salesperson_account_id = v_acct.id)
             + (select count(*) from public.commission_payout cp
                 where cp.salesperson_account_id = v_acct.id)
          into v_comm;

        if p_execute then
            -- -----------------------------------------------------------
            -- (1) People this account was the LAST guardian of.
            --
            -- delete_person is guardian-gated on auth.uid(), so become the departing account
            -- for exactly as long as the loop takes. auth.uid() reads request.jwt.claim.sub
            -- first and falls back to request.jwt.claims, so BOTH are set and BOTH restored;
            -- setting only one leaves a stale value in front of the one that was set.
            -- -----------------------------------------------------------
            v_claims    := coalesce(pg_catalog.current_setting('request.jwt.claims', true), '');
            v_claim_sub := coalesce(pg_catalog.current_setting('request.jwt.claim.sub', true), '');

            perform pg_catalog.set_config('request.jwt.claim.sub', v_acct.id::text, true);
            perform pg_catalog.set_config(
                'request.jwt.claims',
                pg_catalog.json_build_object('sub', v_acct.id::text)::text,
                true);

            for v_person in
                select g.person_id
                  from public.guardianship g
                 where g.account_id = v_acct.id
                   and not exists (
                       select 1 from public.guardianship g2
                        where g2.person_id = g.person_id
                          and g2.account_id <> v_acct.id)
                 order by g.person_id
            loop
                perform public.delete_person(v_person);
            end loop;

            perform pg_catalog.set_config('request.jwt.claim.sub', v_claim_sub, true);
            perform pg_catalog.set_config('request.jwt.claims', v_claims, true);

            -- Post-condition: nobody may be left guarded by this account alone.
            select count(*) into v_left
              from public.guardianship g
             where g.account_id = v_acct.id
               and not exists (
                   select 1 from public.guardianship g2
                    where g2.person_id = g.person_id
                      and g2.account_id <> v_acct.id);
            if v_left <> 0 then
                raise exception
                    'purge_closed_accounts: account % still solely guards % person(s) after the delete_person loop. Refusing to erase the account and strand them.',
                    v_acct.id, v_left;
            end if;

            -- -----------------------------------------------------------
            -- (2) The account's own published blobs: crypto-shred, then delete the rows.
            --     Shredding every blob whatever its state, because a shred is idempotent and
            --     re-enqueueing the R2 object key is a no-op, while SKIPPING an
            --     already-shredded blob would rely on the earlier shred having enqueued it.
            -- -----------------------------------------------------------
            for v_blob in
                select sb.id from public.stream_blob sb
                 where sb.uploaded_by = v_acct.id
                 order by sb.id
                   for update
            loop
                perform public._shred_blob_object(v_blob);
            end loop;

            delete from public.stream_blob sb where sb.uploaded_by = v_acct.id;

            select count(*) into v_left
              from public.stream_blob sb where sb.uploaded_by = v_acct.id;
            if v_left <> 0 then
                raise exception
                    'purge_closed_accounts: % stream_blob row(s) still name account % after the delete. Refusing.',
                    v_left, v_acct.id;
            end if;

            -- -----------------------------------------------------------
            -- (3) The erasure. Deleting auth.users takes the email and cascades to
            --     public.account and everything owned by it.
            -- -----------------------------------------------------------
            delete from auth.users u where u.id = v_acct.id;

            if exists (select 1 from public.account a where a.id = v_acct.id) then
                raise exception
                    'purge_closed_accounts: account % survived the auth.users delete. The cascade did not fire; refusing to report a purge that did not happen.',
                    v_acct.id;
            end if;
            if exists (select 1 from auth.users u where u.id = v_acct.id) then
                raise exception
                    'purge_closed_accounts: auth.users row % survived its own delete. Refusing.',
                    v_acct.id;
            end if;

            -- -----------------------------------------------------------
            -- (4) One audit row per purged account, operator audience. Written with the JWT
            --     claims already restored, so the actor is the operator (null under cron) and
            --     never the account being erased.
            -- -----------------------------------------------------------
            perform public._audit_append(
                null,
                'account.purged',
                'account',
                v_acct.id,
                pg_catalog.jsonb_build_object(
                    'closed_at',                v_closed,
                    'window_days',              30,
                    'persons_deleted',          v_persons,
                    'guardianships_released',   v_released,
                    'blobs_shredded',           v_blobs,
                    'entitlements_removed',     v_ents,
                    'commission_rows_orphaned', v_comm,
                    'armed_reason',             v_reason),
                'operator'::public.audit_audience);
        end if;

        purged_account           := v_acct.id;
        account_closed_at        := v_closed;
        persons_deleted          := v_persons;
        guardianships_released   := v_released;
        blobs_shredded           := v_blobs;
        entitlements_removed     := v_ents;
        commission_rows_orphaned := v_comm;
        executed                 := p_execute;
        return next;
    end loop;

    return;
end;
$$;

comment on function public.purge_closed_accounts(boolean) is
    'PROTOCOL.md 9.5 / data-model.md 7.2 -- the hard delete the 30-day close window has always preceded and which has never existed. Selects accounts closed more than 30 days ago, re-asserts the window per account against a row-locked re-read (an account with closed_at null is never touched), and reports what it would remove. SHIPPED DISARMED: p_execute defaults to false and deletes nothing; p_execute => true additionally requires public.account_purge_control to be armed and RAISES rather than downgrading when it is not. When it does run it deletes, in order: every person this account was the LAST guardian of (through public.delete_person, so the AN18/SB3 withhold tombstone is inherited rather than re-implemented -- a co-guarded child survives), then the account''s own published blobs (crypto-shredded through _shred_blob_object and then DELETED, because a shred leaves the row and the FK still refuses), then the auth.users row, whose CASCADE is the erasure of the account and everything owned by it. Asserts its DELETE privilege on auth.users on every run including dry runs, and asserts both post-conditions. No exception handlers: nothing here is swallowed.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- Operator machinery, not a client surface: no role below the owner may call it.
revoke all on function public.purge_closed_accounts(boolean) from public, anon, authenticated;
