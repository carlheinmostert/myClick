-- 0012_auth_wiring.sql
--
-- Slice 2, Phase 2c — auth wiring. Ties public.account to Supabase Auth
-- (auth.users), completing the FK that 2a (0001) intentionally deferred.
--
-- Implements docs/data-model.md §8.4 (Auth in v1: email magic link; inside an
-- RPC auth.uid() resolves to account_id). This phase is schema-level: no new
-- client-facing surface, no RLS policies (tables stay deny-all), no Swift.
--
-- v1 auth flow (see supabase/README.md "v1 auth flow"):
--   client signInWithOtp({email})  -> magic link emailed
--   first sign-in                  -> GoTrue mints the auth.users row
--   client calls create_account()  -> account.id := auth.uid(), FK satisfied
--
-- Conventions (§7.1, mirrored from 0001-0011): idempotent DDL (guarded with
-- IF [NOT] EXISTS / catalogue checks), so a re-apply is a no-op. No new
-- functions are added here; if one ever is, it must be SECURITY DEFINER with a
-- pinned empty search_path and schema-qualified identifiers.

-- ===========================================================================
-- (1) Drop the random default on account.id.
-- ===========================================================================
-- The account id MUST equal auth.uid() (set by create_account, 0006), never a
-- random value. With the auth.users FK added below, a gen_random_uuid() default
-- would not only be semantically wrong (it would not match the authenticated
-- principal) but would also always violate the FK, since no auth.users row
-- carries that random id. create_account always supplies the id explicitly, so
-- the column needs no default at all. ALTER ... DROP DEFAULT is idempotent
-- (dropping an absent default is a no-op), so no guard is required.
alter table public.account
    alter column id drop default;

-- ===========================================================================
-- (2) FK public.account.id -> auth.users(id), ON DELETE CASCADE.
-- ===========================================================================
-- An account is always backed by a real auth user: the principal exists in
-- GoTrue before create_account provisions its application row.
--
-- ON DELETE CASCADE — the reasoning the task asked to confirm:
--
--   close_account() (0006) is a SOFT delete: it stamps account.closed_at and
--   leaves the row (and its auth.users backing) in place. A 30-day grace window
--   (PROTOCOL.md §9.5 "Account close") precedes the HARD delete. This FK does
--   NOT touch that soft path at all — soft-delete never deletes the auth.users
--   row, so the cascade never fires during the grace window.
--
--   [CITATION CORRECTED BY 0135. This comment said PROTOCOL.md §8.5, which is
--   "The residual, stated plainly" — the capture-time on-disk original, nothing
--   to do with the account lifecycle. Every account-lifecycle comment in this
--   schema carried the same wrong section number from 0001 onwards.]
--
--   The HARD delete is the right-to-erasure path. It is performed by deleting
--   the auth.users row (the single authoritative principal record). ON DELETE
--   CASCADE makes that one deletion propagate to public.account, which in turn
--   cascades through the existing 2a ownership FKs (guardianship, membership,
--   licence, optin, ... all declared ON DELETE CASCADE in 0001-0004).
--
--   [CORRECTED BY 0135, AND THIS ONE IS NOT A TYPO. This paragraph used to end
--   "... licence, optin, embedding, ... cleaning up every dependent application
--   + crypto artifact in one shot", and supabase/README.md repeated it twice.
--   IT IS FALSE, AND MEASURED TO BE FALSE: delete the auth.users row and
--   public.person and public.embedding are both still there. public.person has
--   NO account_id and NO foreign key to public.account — the only edge is the
--   guardianship join table, and embedding/optin/content_key_wrap hang off the
--   PERSON, not the account. So this cascade severs an account's link to the
--   child it guards and leaves the child, and the child's face vector, standing.
--   Reaching them is a decision about guardianship rather than a referential
--   rule: public.purge_closed_accounts (0135) deletes a person, through the
--   existing delete_person, when it removes their LAST guardianship, so a
--   co-guarded child survives one guardian leaving. What is written below about
--   the auth.users delete being the erasure TRIGGER is correct and unchanged;
--   what was wrong was the claim about how far it reaches.]
--
--   So: auth.users delete == the hard-delete trigger; the grace window lives
--   entirely in the soft-delete (closed_at) layer above it. ON DELETE CASCADE
--   is therefore the correct on-delete here — RESTRICT/NO ACTION would block
--   erasure (the account row would pin the auth user), and SET NULL is invalid
--   (account.id is the PK, NOT NULL). Confirmed: CASCADE.
do $$
begin
    if not exists (
        select 1
        from pg_constraint con
        join pg_class      rel on rel.oid = con.conrelid
        join pg_namespace  nsp on nsp.oid = rel.relnamespace
        where nsp.nspname = 'public'
          and rel.relname = 'account'
          and con.contype = 'f'
          and con.conname = 'account_id_auth_users_fk'
    ) then
        alter table public.account
            add constraint account_id_auth_users_fk
            foreign key (id) references auth.users (id) on delete cascade;
    end if;
end
$$;

comment on constraint account_id_auth_users_fk on public.account is
    'data-model.md §8.4 — account.id = auth.uid(); FK to auth.users. ON DELETE CASCADE is the right-to-erasure hard-delete path (close_account''s 30-day soft-delete precedes it, and never deletes the auth.users row).';

-- ===========================================================================
-- (3) Explicit provisioning — NO auto-provision trigger on auth.users.
-- ===========================================================================
-- create_account() (0006) stays the single, explicit provisioning entry point:
-- the client calls it after first sign-in, and it mints account.id := auth.uid()
-- plus the free_personal licence, idempotently. This matches the spec (§8.4) —
-- provisioning is a deliberate client action, not an implicit side effect of an
-- auth row appearing. We add NO on-insert trigger on auth.users. (Were one ever
-- added, it would have to be SECURITY DEFINER, search_path-pinned, and
-- idempotent; there is no concrete reason for it in v1.)
