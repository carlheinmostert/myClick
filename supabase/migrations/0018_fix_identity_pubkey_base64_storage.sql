-- 0018_fix_identity_pubkey_base64_storage.sql
--
-- Reconciliation note (2026-06-20): applied DIRECTLY to the Supabase staging branch
-- during on-device Clicks Slice-1 testing once the admit-on-admission key read was
-- localized to an unparseable identity public key. This file records that change
-- verbatim for promotion; the same SQL is already live on staging. Safe to re-run
-- (drop ... if exists; create or replace; the repair UPDATE is idempotent). See
-- gotcha_postgres_bytea_param_no_base64_decode.

-- Fix: create_account took the identity public key as a `bytea` param while the client sends a
-- base64 STRING. Postgres parsed that string in escape format and stored the literal ASCII of the
-- base64 text (~88 bytes) instead of the 65 raw x963 key bytes. Cross-member reads
-- (fetch_account_pubkey, used by the admin's distribute-on-admit) then handed the client an
-- unparseable key, so admitting a member failed closed. Fix: take the pubkey as base64 TEXT and
-- decode() it in SQL to store RAW bytes -- the same pattern distribute_group_key already uses for
-- wraps. Then repair the rows that were already mis-stored.

-- 1. Recreate create_account with a TEXT pubkey param that is base64-decoded to raw bytes.
drop function if exists public.create_account(text, bytea);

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
        set identity_public_key = coalesce(excluded.identity_public_key, public.account.identity_public_key);
    insert into public.licence (kind, owner_id, assignee_id, subscription_id)
    values ('free_personal', v_account_id, v_account_id, null)
    on conflict do nothing;
    return v_account_id;
end;
$function$;

-- 2. Repair rows that stored the base64 STRING bytes instead of raw key bytes. The stored bytea is
--    the UTF-8 of the base64 text; turn it back into raw bytes. Idempotent + safe: a correct raw
--    P-256 x963 key is exactly 65 bytes, so only the mis-stored rows (~88 bytes) are touched.
update public.account
set identity_public_key = decode(convert_from(identity_public_key, 'UTF8'), 'base64')
where identity_public_key is not null
  and octet_length(identity_public_key) <> 65;
