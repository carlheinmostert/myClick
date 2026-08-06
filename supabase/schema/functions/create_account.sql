-- public.create_account
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0006_accounts_persons.sql, 0018_fix_identity_pubkey_base64_storage.sql, 0032_privacy_review_acl_and_consent_csv.sql, 0085_identity_key_no_silent_clobber.sql.
-- True-latest definition taken from 0085_identity_key_no_silent_clobber.sql.

-- ---------------------------------------------------------------------------
-- 0085 — A second device must not silently steal the first device's identity key
--        (ADR-0048 Stage 0; issue #880)
-- ---------------------------------------------------------------------------
-- `account.identity_public_key` is a SINGLE slot (0001). Registration overwrote it
-- unconditionally, so signing into one account on a second device did not merely
-- fail to get keys -- it took the first device's keys away. And because
-- `CryptoCore.heldGroupKeyVersion` reads wraps from the server rather than a local
-- cache, each device re-registered and re-wrapped on every cold launch, so two
-- devices ping-ponged the account key indefinitely. A mutual-degradation loop,
-- not a static break, and silent apart from the ADR-0019 Option D banner -- whose
-- advice ("re-join, or have an admin re-admit you") is the SEQUENTIAL remedy and
-- cannot resolve a concurrent conflict, because the other device's next launch
-- immediately undoes it.
--
-- create_account is ADR-0048 **Stage 0** only: it STOPS THE DESTRUCTION. It does
-- NOT grant multi-device support -- that needs the per-Click device-key ledger of
-- PROTOCOL.md §6.2 and the per-device recipient wraps of §6.2.2, and Stage 1
-- (per-device wraps) and Stage 2 (the ledger) are indivisible: without the ledger
-- the set of devices a client wraps to is whatever the server returns, which would
-- let a malicious relay insert itself as a decryption target.
--
-- After this migration the FIRST registered device keeps the slot. A later device
-- is not silently accepted; it must take over DELIBERATELY via claim_identity_key
-- (below), which is honest about orphaning the previous device.
--
-- CRITICAL -- `create or replace`, never `drop` + `create`. Migration 0032 exists
-- solely because 0018 dropped and recreated create_account without restating its
-- revoke/grant, which reset the ACL to the PostgreSQL default and left the
-- account-provisioning entry point executable by `public` and `anon` (verified
-- live on staging). `create or replace` preserves the ACL; a drop would silently
-- reintroduce that exact hole. `create_account` restates its revoke/grant anyway,
-- belt and braces, and `claim_identity_key` states its own as a new function;
-- `publish_identity_key` deliberately does not, because 0006 granted it and
-- nothing since has dropped it. All idempotent.
--
-- Idempotent; safe to re-run.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- 1. create_account -- the existing key wins.
-- ---------------------------------------------------------------------------
-- Body is 0018's (the true latest DEFINITION; 0032 restated only the grant).
-- The single behavioural change is the argument order of the coalesce in the
-- conflict clause:
--
--   before: coalesce(excluded.identity_public_key, public.account.identity_public_key)
--           -> the INCOMING key wins whenever it is non-null, i.e. always. Clobber.
--    after: coalesce(public.account.identity_public_key, excluded.identity_public_key)
--           -> the STORED key wins; the incoming key only fills an empty slot.
--
-- So: first device registers; every later device is a no-op here rather than a
-- theft. Re-launching on the ALREADY-registered device stays a no-op too (the
-- stored key is simply re-selected), so this does not disturb the normal path.
create or replace function public.create_account(p_auth_ref text, p_identity_pubkey text default null)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
    v_account_id uuid := auth.uid();
    v_pubkey bytea := case
        when p_identity_pubkey is null then null
        else decode(p_identity_pubkey, 'base64')
    end;
begin
    if v_account_id is null then
        raise exception 'create_account: no authenticated principal (auth.uid() is null)';
    end if;
    insert into public.account (id, auth_provider, auth_ref, identity_public_key)
    values (v_account_id, 'email', p_auth_ref, v_pubkey)
    on conflict (id) do update
        -- ADR-0048 Stage 0: stored key wins. A second device never overwrites.
        set identity_public_key = coalesce(public.account.identity_public_key, excluded.identity_public_key);
    -- THIS ROW IS THE SIGNUP TRIAL. IT IS A BILLING-CRITICAL WRITE (ADR-0042).
    --
    -- It looks like a housekeeping insert and it is not. This one free_personal
    -- licence is the whole free tier: a time-limited PHOTOGRAPHER licence, so it
    -- grants capture in ANY Click and — because a photographer licence carries
    -- the streaming product — receiving too. When it runs out the account has
    -- nothing and pays. There is no permanent free capture right any more.
    --
    -- created_at IS THE CLOCK. There is no expiry column anywhere; the trial ends
    -- at created_at + public._signup_trial_window(). Both gates read exactly that
    -- — _licence_applies_to_click for capture and _stream_entitlement_admits for
    -- receive — so the two halves of the product expire together instead of on
    -- two clocks that can disagree, which is what they used to do.
    --
    -- `on conflict do nothing` IS WHAT STOPS THE CLOCK BEING RESET. The client
    -- calls create_account on EVERY COLD LAUNCH, not once at signup. Without this
    -- clause — or with a `do update` that touched created_at — an account would
    -- renew its free 30 days by force-quitting and reopening the app, and the
    -- paid tier would be optional. The partial unique index on
    -- (owner_id) where kind = 'free_personal' is what this conflict fires on;
    -- deleting that index makes this insert start minting a fresh trial per
    -- launch, silently.
    --
    -- Anything that changes this row's created_at is extending or ending somebody
    -- funded access. Treat it as a billing change, not a data fix.
    insert into public.licence (kind, owner_id, assignee_id, subscription_id)
    values ('free_personal', v_account_id, v_account_id, null)
    on conflict do nothing;
    return v_account_id;
end;
$function$;

comment on function public.create_account(text, text) is
    'data-model.md §7.2 — provisions the caller''s account. ADR-0048 Stage 0: the '
    'stored identity_public_key WINS; a second device fills an empty slot only and '
    'never overwrites. Deliberate takeover goes through claim_identity_key.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- 0032_privacy_review_acl_and_consent_csv.sql
--
-- PRE-PRODUCTION PRIVACY REVIEW — two SHOULD-FIX items closed before the
-- staging -> main promotion. Both are SQL-only.
--
-- ---------------------------------------------------------------------------
-- FIX 3a — restate the create_account ACL lost in migration 0018.
-- ---------------------------------------------------------------------------
-- 0006 created create_account(text, bytea) and locked it down: revoke execute
-- from public + anon, grant to authenticated (the house ACL for every RPC).
-- 0018 then changed the signature (the identity pubkey param moved from bytea to
-- a base64 text param) by `drop function create_account(text, bytea)` followed by
-- `create or replace create_account(text, text)` -- but it NEVER restated the
-- revoke/grant. A drop+create resets a function's ACL to the PostgreSQL default,
-- under which PUBLIC may execute. So create_account(text, text) has been
-- executable by `public` and `anon` since 0018 (verified live on the staging
-- branch: grants showed PUBLIC:EXECUTE, anon:EXECUTE). create_account is the
-- account-provisioning entry point; it must be authenticated-only, exactly as
-- 0006 intended. This restates the lock against the CURRENT (text, text)
-- signature. Idempotent; safe to re-run.
--
-- (Audit note for the reviewer: every other drop+recreate in 0006-0029 -- 0013,
-- 0015, 0020, 0022, 0023, 0024, 0025, 0027 -- DID restate its revoke/grant for
-- the recreated signature. 0018 is the only grant-loss in the set.)
revoke execute on function public.create_account(text, text) from public, anon;
grant  execute on function public.create_account(text, text) to authenticated;
revoke execute on function public.create_account(text, text) from public, anon;
grant  execute on function public.create_account(text, text) to authenticated;
