-- 0100_test_rig_account_flag.sql
--
-- The A-B automated testing rig needs a HARD, data-driven boundary so reset_test_account_world()
-- can tear down a test account's world while making it structurally impossible to run against a
-- real account. This migration owns that boundary's DDL: a boolean flag column on account,
-- defaulting FALSE (every real account is a non-test account), plus a one-shot backfill that flags
-- exactly the two long-lived rig accounts by email.
--
-- The reset RPC itself is a CANONICAL FUNCTION (ADR-0050) at
-- supabase/schema/functions/reset_test_account_world.sql — deliberately NOT defined here. This
-- migration owns only the column + the backfill (a historical data event; schema/README.md
-- "What still belongs in a migration").
--
-- Additive + idempotent: add column if not exists; the backfill only ever sets true.

-- ===========================================================================
-- 1. The flag. NOT NULL DEFAULT false so every existing and future account is a
--    non-test account unless explicitly promoted. Server-blind metadata (a boolean).
-- ===========================================================================
alter table public.account
  add column if not exists is_test_rig boolean not null default false;

comment on column public.account.is_test_rig is
  'A-B testing rig — TRUE only for the two throwaway automated-test accounts. reset_test_account_world() raises for any account where this is not TRUE, so the destructive reset can never touch a real account. Set by migration 0100''s email backfill; default FALSE for every real account.';

-- ===========================================================================
-- 2. Flag the two rig accounts by email (one-shot backfill; a historical event,
--    never re-derived). Resolve email -> account via auth.users
--    (account.id = auth.uid() = auth.users.id), the same route get_account_id_by_email
--    uses. Idempotent (only ever sets true).
--
--    Both accounts MUST have signed in at least once (so their account row exists) before
--    this migration is applied — the backfill flags only rows that already exist. If a rig
--    account is recreated later, re-run this UPDATE (it is idempotent).
-- ===========================================================================
update public.account a
   set is_test_rig = true
  from auth.users u
 where u.id = a.id
   and lower(u.email) in (lower('oxen_gravel0m@icloud.com'), lower('0.layover_pigment@icloud.com'));
