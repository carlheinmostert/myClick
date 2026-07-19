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
-- This migration is ADR-0048 **Stage 0** only: it STOPS THE DESTRUCTION. It does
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
    insert into public.licence (kind, owner_id, assignee_id, subscription_id)
    values ('free_personal', v_account_id, v_account_id, null)
    on conflict do nothing;
    return v_account_id;
end;
$function$;

revoke execute on function public.create_account(text, text) from public, anon;
grant  execute on function public.create_account(text, text) to authenticated;

comment on function public.create_account(text, text) is
    'data-model.md §7.2 — provisions the caller''s account. ADR-0048 Stage 0: the '
    'stored identity_public_key WINS; a second device fills an empty slot only and '
    'never overwrites. Deliberate takeover goes through claim_identity_key.';

-- ---------------------------------------------------------------------------
-- 2. publish_identity_key -- fail loud on a conflict instead of replacing.
-- ---------------------------------------------------------------------------
-- Body is 0006's (the only definition). This is an EXPLICIT publish call, so
-- unlike create_account it raises rather than quietly no-opping when the caller's
-- key differs from the stored one -- an explicit act that cannot do what it says
-- must say so (no silent fallbacks). Re-publishing the SAME key stays idempotent.
--
-- Signature is left as (bytea) deliberately. Changing it to text (the 0018
-- base64-in-text pattern) is a caller-visible break and is out of scope for a
-- stop-the-bleeding migration; this function's storage path is unchanged.
create or replace function public.publish_identity_key(p_pubkey bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_existing bytea;
begin
    if v_account_id is null then
        raise exception 'publish_identity_key: no authenticated principal';
    end if;
    if p_pubkey is null then
        raise exception 'publish_identity_key: pubkey must not be null';
    end if;

    select identity_public_key into v_existing
      from public.account
     where id = v_account_id and closed_at is null;

    if not found then
        raise exception 'publish_identity_key: no live account for caller';
    end if;

    -- Same key: idempotent no-op. This is the ordinary re-launch path.
    if v_existing is not null and v_existing = p_pubkey then
        return;
    end if;

    -- Different key: this is a second device. ADR-0048 Stage 0 -- refuse, loudly.
    -- Silently replacing here is precisely what orphaned the first device.
    if v_existing is not null then
        raise exception
            'publish_identity_key: this account is already registered to a different device. '
            'Use claim_identity_key(p_force => true) to take over deliberately (ADR-0048 Stage 0, #880).';
    end if;

    update public.account
       set identity_public_key = p_pubkey
     where id = v_account_id
       and closed_at is null;
end;
$$;

comment on function public.publish_identity_key(bytea) is
    'data-model.md §7.2 — registers the caller''s Secure Enclave public key. ADR-0048 '
    'Stage 0: idempotent for the same key, RAISES for a different one. It no longer '
    '"replaces" — the earlier new-device path silently orphaned the prior device.';

-- ---------------------------------------------------------------------------
-- 3. claim_identity_key -- the deliberate, honest takeover.
-- ---------------------------------------------------------------------------
-- The escape hatch Stage 0 owes the user: with the slot held by another device,
-- there must be SOME way to say "this device is mine now". It is deliberately
-- explicit (p_force must be passed true) and deliberately honest in its return
-- value about what it did, so the client can tell the user the previous device
-- will stop recognising until it claims back.
--
-- Takes TEXT and decodes in-SQL, matching 0018's create_account: a bytea
-- parameter fed a base64 string stores the base64 LITERAL, which is the bug 0018
-- exists to repair. Do not "simplify" this to bytea.
--
-- Validates the 65-byte P-256 X9.63 uncompressed length (0x04 || X[32] || Y[32])
-- for the same reason 0018's repair used it: it is the cheap invariant that
-- catches a base64-string-as-bytes mis-store.
create or replace function public.claim_identity_key(
    p_pubkey text,
    p_force  boolean default false
)
returns text   -- 'registered' | 'unchanged' | 'claimed'
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_pubkey bytea;
    v_existing bytea;
begin
    if v_account_id is null then
        raise exception 'claim_identity_key: no authenticated principal';
    end if;
    if p_pubkey is null then
        raise exception 'claim_identity_key: pubkey must not be null';
    end if;

    v_pubkey := decode(p_pubkey, 'base64');
    if octet_length(v_pubkey) <> 65 then
        raise exception
            'claim_identity_key: expected a 65-byte P-256 X9.63 public key, got % bytes '
            '(a base64 string stored as bytes is the classic cause)', octet_length(v_pubkey);
    end if;

    select identity_public_key into v_existing
      from public.account
     where id = v_account_id and closed_at is null
       for update;

    if not found then
        raise exception 'claim_identity_key: no live account for caller';
    end if;

    if v_existing is null then
        update public.account set identity_public_key = v_pubkey where id = v_account_id;
        return 'registered';
    end if;

    if v_existing = v_pubkey then
        return 'unchanged';
    end if;

    if not p_force then
        raise exception
            'claim_identity_key: another device holds this account''s identity key. '
            'Pass p_force => true to take over (the other device will stop opening Clicks '
            'until it claims back). ADR-0048 Stage 0, #880.';
    end if;

    update public.account set identity_public_key = v_pubkey where id = v_account_id;
    return 'claimed';
end;
$$;

revoke execute on function public.claim_identity_key(text, boolean) from public, anon;
grant  execute on function public.claim_identity_key(text, boolean) to authenticated;

comment on function public.claim_identity_key(text, boolean) is
    'ADR-0048 Stage 0 (#880) — deliberate device takeover of the single identity-key '
    'slot. Returns registered | unchanged | claimed. p_force is required to displace '
    'another device. Retired when Stage 1 gives an account many device rows.';
