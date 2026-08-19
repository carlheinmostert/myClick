-- 0135_purge_closed_accounts.sql
--
-- THE HARD DELETE HAS NEVER EXISTED, AND THE DOCUMENTATION HAS SAID IT DOES SINCE 0012.
--
-- close_account() stamps closed_at and calls that a soft delete, "a 30-day grace window
-- preceding the hard delete" (PROTOCOL.md 9.5, data-model.md 7.2). Migration 0012 wrote down how
-- the hard delete would work -- delete the auth.users row and let ON DELETE CASCADE do the rest --
-- and nothing was ever built to do it. ADR-0057 already recorded that gap in prose and worked
-- around it for one column (organisation_membership.contact_email is erased AT close time
-- precisely because nothing was ever going to come along later). This migration is the schema
-- half of finally building the thing itself. The function bodies live in
-- supabase/schema/functions/ (ADR-0050), not here.
--
-- Every claim in this header was MEASURED on a throwaway clone of the full chain
-- (myclick_tmpl -> rig_acctpurge, migrations 0129-0133 plus the canonical function set),
-- 2026-08-19. Nothing here is reasoned from reading the schema.
--
-- ===========================================================================
-- THE CASCADE DOES NOT REACH THE FACE DATA, AND THAT IS THE WHOLE PROBLEM
-- ===========================================================================
-- 0012 claimed the auth.users delete "cascades through the existing 2a ownership FKs
-- (guardianship, membership, licence, optin, embedding, ...), cleaning up every dependent
-- application + crypto artifact in one shot". supabase/README.md repeated it twice. It is false,
-- and all three are corrected in this same change.
--
-- Measured, by execution rather than by reading: seed an account, a person it guards, and that
-- person's embedding; delete the auth.users row; then count what is left.
--
--     auth.users        0     gone
--     public.account    0     gone      (the 0012 cascade, working exactly as described)
--     guardianship      0     gone      (guardianship.account_id -> account, CASCADE)
--     person            1     LEFT
--     embedding         1     LEFT
--
-- public.person has NO account_id column and NO foreign key to public.account at all. The only
-- edge between an account and a person is the guardianship join table, and embedding, optin and
-- content_key_wrap hang off the PERSON. So the cascade severs the account's link to the child and
-- leaves the child -- and the child's face vector -- standing, unowned and unreachable, forever.
-- "Your child's face data is gone" was not true of the design 0012 described.
--
-- Reaching it needs a decision rather than a foreign key, because the answer differs by case, and
-- Carl took it on 2026-08-18: THE PURGE DELETES A PERSON WHEN IT REMOVES THEIR LAST GUARDIANSHIP.
-- A child with two guardians survives one of them leaving -- their remaining guardian still guards
-- them and their opt-ins are still live. A child with one guardian goes when that guardian goes.
-- That is the only reading under which the promise is true and the co-guarded child is not
-- collateral damage. purge_closed_accounts calls the EXISTING public.delete_person to do it rather
-- than opening a second deletion path, so the tombstone rule AN18/SB3 established (a
-- withdrawn-then-deleted child's photos must never re-deliver) is inherited rather than
-- re-implemented and re-broken.
--
-- ===========================================================================
-- FOUR FOREIGN KEYS BLOCK THE auth.users DELETE. THREE ARE CHANGED HERE; ONE IS NOT.
-- ===========================================================================
-- Enumerated from the live catalogue at the 0133 chain head, not from memory. All four columns
-- are NOT NULL:
--
--   stream_blob.uploaded_by                    NO ACTION   not null
--   stream_entitlement.account_id              NO ACTION   not null
--   commission_accrual.salesperson_account_id  RESTRICT    not null
--   commission_payout.salesperson_account_id   RESTRICT    not null
--
-- --------------------------------------------------------------------------
-- (a) stream_entitlement.account_id: NO ACTION -> CASCADE.
-- --------------------------------------------------------------------------
-- An entitlement is the account's own receive grant. It is account-owned data in exactly the
-- sense the other ~30 ownership FKs are, so it goes with the account, by the same rule and
-- through the same mechanism. NOT NULL stays: CASCADE removes the row rather than blanking the
-- column, so there is no null to allow.
--
-- The alternative that was considered and rejected was leaving it NO ACTION and having the purge
-- delete these rows explicitly, on the argument that a strict constraint keeps any FUTURE
-- account-delete path failing loud rather than quietly dropping somebody's paid entitlement. That
-- argument is real for stream_blob (below), where the row's disappearance strands bytes nothing
-- else will ever collect. It is not real here: an entitlement is a row and only a row, nothing
-- outside Postgres depends on it, and _release_sponsored_receive -- which restores a
-- pre-sponsorship snapshot out of these rows -- can never be asked to restore a snapshot for an
-- account that no longer exists.
--
-- --------------------------------------------------------------------------
-- (b) commission_accrual + commission_payout: RESTRICT -> SET NULL, NOT NULL dropped.
-- --------------------------------------------------------------------------
-- These two are an IMMUTABLE FINANCIAL LEDGER (ADR-0055 2.5: the row "records the rate and the
-- revenue at the time"). A salesperson closing their account must not delete the record of money
-- the business accrued or paid -- that is a book, and books are kept. CASCADE would destroy it,
-- which is why CASCADE is not what this does.
--
-- SET NULL keeps the money and drops the person, which is the same carve-out already settled for
-- the audit log (ADR-0057 8, restated in 0133): erasure clears the TRANSACTIONAL environment;
-- records kept for traceability and for the books are retained. The columns must lose NOT NULL
-- for SET NULL to be legal at all, and losing it costs nothing: nothing reads these tables by
-- salesperson. Verified across the whole repo -- the only writer is
-- accrue_organisation_commission, which resolves the salesperson from
-- organisation.salesperson_account_id (the mutable assignment), dedupes on
-- (organisation_id, period_start, period_end), and never joins an accrual back to an account;
-- there is no reader RPC, no console query, no client code. A NULL here therefore cannot change
-- any answer, which is exactly the property that makes SET NULL safe here and makes it a privacy
-- regression on stream_blob.uploaded_by.
--
-- --------------------------------------------------------------------------
-- (c) stream_blob.uploaded_by STAYS NO ACTION. IT MUST NEVER BECOME SET NULL.
-- --------------------------------------------------------------------------
-- Measured on the clone, by dropping the NOT NULL and executing the delivery RPC as a recipient
-- against a blob the recipient's own guardian had withdrawn a child from:
--
--     uploader SET   -> REFUSED: "blob not deliverable to caller (scope/withdrawal)"
--     uploader NULL  -> RETURNED the ciphertext
--
-- The mechanism is a three-valued-logic hole. fetch_stream_blob_ciphertext computes
-- v_is_own := (uploaded_by = auth.uid()) and then guards every receive check with
-- `if not v_is_own then ... end if`. With a NULL uploader v_is_own is NULL, `not NULL` is NULL,
-- the branch is not taken, and the function skips receive-scope narrowing, the entitlement check,
-- the Flow meter AND clause 5 -- the standing withdrawal withhold -- before returning the
-- ciphertext. A guardian's strongest consent action, undone by an unrelated account being erased.
--
-- CASCADE is wrong too, for a different reason: the ciphertext bytes live on Cloudflare R2, and
-- the only thing that ever enqueues an R2 object for deletion is _shred_blob_object. A cascade
-- would drop the row and leave the bytes on R2 with nothing left pointing at them -- a silent byte
-- leak, and the row that would have told anyone about it is the row being deleted.
--
-- So the constraint stays NO ACTION and the purge deals with these rows deliberately: it
-- crypto-shreds every blob the departing account published (discarding the wrap, which is the
-- moment the ciphertext becomes unrecoverable, and enqueueing the R2 byte delete) and THEN deletes
-- the rows. NO ACTION is doing real work here -- it is what guarantees any future account-delete
-- path that forgets to shred fails loud instead of leaking bytes.
--
-- ON THE RECORD, BECAUSE IT WAS THE OBVIOUS HOPE AND IT IS FALSE: SHREDDING ALONE DOES NOT
-- DISSOLVE THIS BLOCKER. Measured -- shred a live blob, then delete the auth.users row:
-- "update or delete on table account violates foreign key constraint
-- stream_blob_uploaded_by_fkey on table stream_blob". _shred_blob_object sets
-- wrapped_blob_key = null, state = 'shredded', bumps version and enqueues the storage path; the
-- stream_blob ROW survives by design (the husk is what the delivery path reads to refuse a
-- shredded blob at clause 4). So the FK still refuses after a shred, and it is the purge's own
-- explicit DELETE that clears it. Also measured: the stream_blob_r2_deletion row SURVIVES that
-- delete (it is keyed by storage_path and carries no FK to stream_blob), so the queued byte
-- delete is not lost with the row.
--
-- ===========================================================================
-- AND THE JOB IS SHIPPED DISARMED
-- ===========================================================================
-- Carl's fourth decision: dry-run only, no refusal threshold. There are ZERO closed accounts on
-- staging and zero in production -- close_account has never been called, and ApiClient's
-- closeAccount() has no callers because no UI reaches it. There is therefore no data shape to
-- derive a "refuse if this run would purge more than N accounts" number from, and a guessed number
-- presented as a measured safety limit is worse than an honest "not enabled": it reads like
-- evidence and is not.
--
-- So the control table below starts DISARMED and expires. Arming is one deliberate line
-- (public.arm_account_purge, which demands an exact confirmation phrase and a written reason), it
-- lasts one hour, and it is required IN ADDITION to the caller passing p_execute => true. Two
-- independent teeth, neither sufficient alone: a scheduled or fat-fingered call cannot delete
-- anything, and an arming left switched on cannot outlive the sitting that armed it.
--
-- NOTHING IS SCHEDULED. No pg_cron entry is created here, and that is deliberate rather than
-- forgotten. pg_cron discards a function's return value, so a scheduled dry run would produce no
-- report, write no row, and prove nothing except that the job did not raise -- daily, forever.
-- Installing the schedule is the other half of the same deliberate act that arms it, and belongs
-- in the migration that enables the purge for real.
--
-- Conventions: additive, idempotent DDL (guarded), one transaction, no transaction control.

-- ===========================================================================
-- 1. The arming control. One row, and the primary key is what keeps it one row.
-- ===========================================================================
create table if not exists public.account_purge_control (
    id           boolean primary key default true,
    armed_until  timestamptz,
    armed_reason text,
    armed_by     uuid references public.account (id) on delete set null,
    armed_at     timestamptz,
    constraint account_purge_control_singleton
        check (id),
    constraint account_purge_control_reason_required
        check (armed_until is null or (armed_reason is not null and btrim(armed_reason) <> ''))
);

insert into public.account_purge_control (id) values (true)
on conflict (id) do nothing;

alter table public.account_purge_control enable row level security;
revoke all on public.account_purge_control from anon, authenticated;

comment on table public.account_purge_control is
    'The arming switch for public.purge_closed_accounts, and the reason the job cannot delete anybody by accident. One row, held to one row by a boolean primary key with a CHECK that it is true. Starts DISARMED (armed_until null) and every arming EXPIRES, so the switch cannot be left on: arming is a deliberate act through public.arm_account_purge, which demands an exact confirmation phrase and a written reason. Arming alone still deletes nothing -- the caller must ALSO pass p_execute => true -- and passing p_execute => true while disarmed RAISES rather than quietly downgrading to a dry run. Deny-all RLS, no client grants; the operator reads and writes it through the arming functions.';

comment on column public.account_purge_control.armed_until is
    'Null = disarmed, which is the shipped state and the state it returns to on its own. arm_account_purge sets it to now() + 1 hour. purge_closed_accounts(p_execute => true) refuses unless this is in the future.';

comment on column public.account_purge_control.armed_reason is
    'Why this arming happened, in words, required by CHECK whenever armed_until is set. It is copied onto the audit row of every account the armed run purges, so the reason is attached to the deletions it authorised rather than only to the arming.';

comment on column public.account_purge_control.armed_by is
    'The account that armed the purge, when a human operator armed it under their own JWT; null when armed from a service-role or cron connection with no principal. SET NULL rather than CASCADE so an operator later closing their own account cannot erase the record that an arming happened.';

comment on column public.account_purge_control.armed_at is
    'When the arming happened. Kept after expiry: armed_until going stale is how the switch turns itself off, and this column is what still says when it was last thrown.';

-- ===========================================================================
-- 2. stream_entitlement.account_id: NO ACTION -> CASCADE.
--
--    Guarded on the CURRENT delete rule ('a' = NO ACTION) so a re-apply is a no-op and this can
--    never re-tighten a constraint some later migration deliberately loosened. NOT NULL is left
--    alone: CASCADE deletes the row, so no null is ever written.
-- ===========================================================================
do $$
begin
    if exists (
        select 1
        from pg_constraint con
        join pg_class     rel on rel.oid = con.conrelid
        join pg_namespace nsp on nsp.oid = rel.relnamespace
        where nsp.nspname = 'public'
          and rel.relname = 'stream_entitlement'
          and con.conname = 'stream_entitlement_account_id_fkey'
          and con.confdeltype = 'a'          -- still NO ACTION: this is the one-way change
    ) then
        alter table public.stream_entitlement
            drop constraint stream_entitlement_account_id_fkey;
        alter table public.stream_entitlement
            add constraint stream_entitlement_account_id_fkey
            foreign key (account_id) references public.account (id) on delete cascade;
    end if;
end
$$;

-- ===========================================================================
-- 3. commission_accrual + commission_payout: RESTRICT -> SET NULL.
--
--    Rationale in the header. Both halves are needed and the order matters: SET NULL cannot be
--    declared against a NOT NULL column, so the constraint is dropped, the column relaxed, and
--    the constraint re-added. Guarded on the CURRENT delete rule ('r' = RESTRICT) for the same
--    reason as above.
-- ===========================================================================
do $$
declare
    r record;
begin
    for r in
        select 'commission_accrual'::text as tbl,
               'commission_accrual_salesperson_account_id_fkey'::text as con
        union all
        select 'commission_payout',
               'commission_payout_salesperson_account_id_fkey'
    loop
        if exists (
            select 1
            from pg_constraint con
            join pg_class     rel on rel.oid = con.conrelid
            join pg_namespace nsp on nsp.oid = rel.relnamespace
            where nsp.nspname = 'public'
              and rel.relname = r.tbl
              and con.conname = r.con
              and con.confdeltype = 'r'      -- still RESTRICT: this is the one-way change
        ) then
            execute format('alter table public.%I drop constraint %I', r.tbl, r.con);
            execute format('alter table public.%I alter column salesperson_account_id drop not null', r.tbl);
            execute format(
                'alter table public.%I add constraint %I foreign key (salesperson_account_id) '
                'references public.account (id) on delete set null', r.tbl, r.con);
        end if;
    end loop;
end
$$;

comment on column public.commission_accrual.salesperson_account_id is
    'The salesperson this accrual was earned by, at the moment it was computed. ON DELETE SET NULL, and NULLABLE since 0135: an account purge must not destroy a financial record, so the money survives the person. Nothing reads this table by salesperson -- the only writer is accrue_organisation_commission, which resolves the salesperson from organisation.salesperson_account_id and dedupes on (organisation_id, period_start, period_end) without ever joining an accrual back to an account -- so a NULL here cannot change any answer. That is precisely why SET NULL is safe here and is a privacy regression on stream_blob.uploaded_by, where a NULL publisher makes the delivery gate skip every receive check.';

comment on column public.commission_payout.salesperson_account_id is
    'The salesperson this payout was made to. ON DELETE SET NULL, and NULLABLE since 0135, for the reason on commission_accrual.salesperson_account_id: an account purge severs the person and keeps the book.';

-- ===========================================================================
-- 4. Restate the comments that now carry a decision -- including on the two objects this
--    migration deliberately did NOT change. Saying so on the constraint itself is the point: the
--    next person to hit the blocked delete finds the reasoning on the object that blocked them,
--    not three files away.
--
--    The PROTOCOL.md citations are corrected here too. Account close is 9.5, "Account close".
--    8.5 is "The residual, stated plainly", which is about the capture-time on-disk original and
--    has nothing to do with the account lifecycle. Every account-lifecycle comment in this schema
--    has cited 8.5 since 0001.
-- ===========================================================================
comment on column public.account.closed_at is
    'Soft-delete stamp (data-model.md 7.2, PROTOCOL.md 9.5 "Account close"). NULL = live. close_account() sets it; nothing anywhere clears it, so a close is one-way today and the 30-day window has no recovery path in the schema. public.purge_closed_accounts is the hard delete the window precedes -- shipped in 0135 DISARMED, reporting what it would do and deleting nothing. Earlier comments on this column cited PROTOCOL.md 8.5, which is the capture-time on-disk residual and not this.';

comment on constraint account_id_auth_users_fk on public.account is
    'data-model.md 8.4 -- account.id = auth.uid(); FK to auth.users. ON DELETE CASCADE is the right-to-erasure hard-delete path (close_account''s 30-day soft delete precedes it and never deletes the auth.users row; PROTOCOL.md 9.5). WHAT THE CASCADE ACTUALLY REACHES, corrected in 0135 after being measured: it removes public.account and everything that hangs off it by an ownership FK -- membership, guardianship, licence, group_key_wrap, push_token, flow_usage_period and the rest. IT DOES NOT REACH public.person, which has no account_id and no FK to account, and therefore does not reach the embedding, optin or content_key_wrap rows that hang off the PERSON. A guarded child and their face vector survive the cascade untouched. Deleting them is a decision about guardianship, not a referential rule, and public.purge_closed_accounts is what takes it: a person is deleted, via delete_person, when the purge removes their LAST guardianship.';

comment on constraint stream_blob_uploaded_by_fkey on public.stream_blob is
    'NO ACTION, deliberately, and reviewed again in 0135. NOT SET NULL: fetch_stream_blob_ciphertext computes v_is_own := (uploaded_by = auth.uid()), and a NULL publisher makes `not v_is_own` NULL, so the whole receive branch is skipped -- receive-scope narrowing, entitlement, the Flow meter and clause 5, the standing withdrawal withhold. Measured: uploader set -> refused; uploader NULL -> ciphertext returned. NOT CASCADE either: the bytes live on R2 and only _shred_blob_object ever enqueues them for deletion, so a cascade would drop the row and strand the ciphertext. An account purge must crypto-shred these blobs and then delete the rows explicitly, which is what purge_closed_accounts does -- shredding alone leaves the row standing and this constraint still refuses (measured). This constraint is what makes a path that forgets fail loud.';

comment on constraint stream_entitlement_account_id_fkey on public.stream_entitlement is
    'ON DELETE CASCADE since 0135. An entitlement is the account''s own receive grant and goes with the account, by the same ownership rule as every other CASCADE on this schema. Leaving it NO ACTION and deleting the rows from purge_closed_accounts was considered: the fail-loud argument that justifies NO ACTION on stream_blob.uploaded_by does not carry here, because an entitlement is a row and only a row -- nothing outside Postgres depends on it, and _release_sponsored_receive can never be asked to restore a pre-sponsorship snapshot for an account that no longer exists.';
