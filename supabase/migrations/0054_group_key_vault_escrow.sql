-- 0054_group_key_vault_escrow.sql
--
-- ADR-0019 Option B — group-key vault escrow + recover/re-wrap.
--
-- WHY this exists (the durability gap it closes). The account identity key is
-- Secure-Enclave-bound and is NEVER escrowed (IdentityKeyStore.persist sets
-- kSecAttrSynchronizable = false; PROTOCOL.md §3.1/§10). On reinstall or sign-out a
-- FRESH identity key is generated, so every `group_key_wrap` row sealed to the OLD
-- identity key is orphaned: the device can no longer unwrap the Click's group key, the
-- roster fails to decrypt, and the peer Click silently stops recognising. Option D now
-- SURFACES this (decryptRoster sets groupKeyUnavailable; the orphaned-Click banner). The
-- account's own family survives only because the VAULT key IS escrowed to iCloud Keychain
-- (VaultKeyStore.escrow sets kSecAttrSynchronizable = true).
--
-- THE FIX (Option B). For Clicks the account OWNS / ADMINISTERS, additionally escrow the
-- group key under the account's VAULT key: seal the current group key with
-- VaultCryptoService.wrapContentKeyUnderVault and store the ciphertext here, keyed by
-- (account, group_key_version). On identity-key loss the client recovers the vault key from
-- iCloud, unseals the group key, and RE-WRAPS it under the fresh identity key via the
-- existing `distribute_group_key` path (0009). No new wrapping scheme — the vault wrap reuses
-- the exact AES-256-GCM seal the per-person content-key vault wrap already uses (§4.1/§6.3).
--
-- WHAT this migration adds.
--   1. group_key_vault_wrap — one opaque ciphertext per (account, group_key_version): the
--      Click group key sealed under that account's vault key. Deny-all RLS; reached only
--      through the two SECURITY DEFINER RPCs below.
--   2. put_group_key_vault_wrap(group_key_version_id, wrapped_group_key) — write the escrow
--      ciphertext for the caller's own account. is_admin-gated on the resolved Click AND
--      account_id = auth.uid(). Idempotent upsert.
--   3. fetch_my_group_key_vault_wraps(click_id) — read back the caller's own escrow
--      ciphertexts for a Click, across all versions, ordered by version. is_member-gated.
--
-- POSTURE. SECURITY DEFINER, empty search_path, every identifier schema-qualified, EXECUTE
-- to authenticated only (revoke public + anon) — identical to 0009 / 0029. The server stores
-- and returns opaque bytea/base64; it never interprets the wrap (PROTOCOL.md out of scope).

-- ---------------------------------------------------------------------------
-- group_key_vault_wrap (§4.2 extension) — a GroupKeyVersion sealed for one
-- account UNDER THAT ACCOUNT'S VAULT KEY (not its identity key).
-- The escrow counterpart of group_key_wrap: identical shape, but the outer key
-- is the iCloud-escrowed vault key, so it survives identity-key loss.
-- ---------------------------------------------------------------------------
create table group_key_vault_wrap (
    account_id           uuid not null references public.account (id) on delete cascade,
    group_key_version_id uuid not null references public.group_key_version (id) on delete cascade,
    -- The group key wrapped under the account's VAULT key (AES-256-GCM). Opaque bytea.
    wrapped_group_key    bytea not null,
    created_at           timestamptz not null default now(),
    -- One escrow wrap per (account, version).
    primary key (account_id, group_key_version_id)
);

create index group_key_vault_wrap_gkv_idx on group_key_vault_wrap (group_key_version_id);

comment on table group_key_vault_wrap is
    'ADR-0019 Option B — a group-key version sealed under an account''s vault key (iCloud-escrowed) for durability across identity-key loss; opaque bytea.';

-- Deny-all RLS (§8.1) — no policies, no client grants. Reached only via the RPCs below.
alter table group_key_vault_wrap enable row level security;

-- ---------------------------------------------------------------------------
-- put_group_key_vault_wrap(group_key_version_id, wrapped_group_key)  [P]
--   Escrows the caller's OWN group-key vault wrap for one version (ADR-0019
--   Option B). Resolves the Click via group_key_version, then gates on
--   is_admin(click_id) (only an admin of the Click escrows its key) AND writes
--   strictly for account_id = auth.uid() (an account escrows only its own wrap).
--   Idempotent upsert on (account, version). wrapped_group_key is base64.
-- ---------------------------------------------------------------------------
create or replace function public.put_group_key_vault_wrap(
    p_group_key_version_id uuid,
    p_wrapped_group_key    text   -- base64 of the vault-wrapped group key
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id   uuid;
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'put_group_key_vault_wrap: no authenticated principal';
    end if;
    if p_wrapped_group_key is null then
        raise exception 'put_group_key_vault_wrap: wrapped_group_key must not be null';
    end if;

    -- Resolve the Click that owns this version (and prove the version exists).
    select gkv.click_id into v_click_id
      from public.group_key_version gkv
     where gkv.id = p_group_key_version_id;

    if v_click_id is null then
        raise exception 'put_group_key_vault_wrap: unknown group_key_version_id %', p_group_key_version_id;
    end if;

    -- Only an admin of the Click escrows its group key (Option B scope).
    if not public.is_admin(v_click_id) then
        raise exception 'put_group_key_vault_wrap: caller is not an admin of %', v_click_id;
    end if;

    insert into public.group_key_vault_wrap (account_id, group_key_version_id, wrapped_group_key)
    values (v_account_id, p_group_key_version_id, decode(p_wrapped_group_key, 'base64'))
    on conflict (account_id, group_key_version_id) do update
        set wrapped_group_key = excluded.wrapped_group_key;
end;
$$;

comment on function public.put_group_key_vault_wrap(uuid, text) is
    'ADR-0019 Option B — escrows the caller''s own group-key vault wrap for one version (opaque base64); is_admin-gated on the resolved Click, writes only for auth.uid().';

-- ---------------------------------------------------------------------------
-- fetch_my_group_key_vault_wraps(click_id)  [P]
--   Returns the caller's OWN group-key vault wraps for a Click, across every
--   version, ordered by version (ADR-0019 Option B recovery). is_member-gated;
--   returns only account_id = auth.uid() rows. Opaque base64 bytea — the
--   caller's iCloud-escrowed vault key unseals them on-device.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_my_group_key_vault_wraps(p_click_id uuid)
returns table (
    group_key_version_id uuid,
    version              integer,
    wrapped_group_key    text   -- base64
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if not public.is_member(p_click_id) then
        raise exception 'fetch_my_group_key_vault_wraps: caller is not a member of %', p_click_id;
    end if;

    return query
        select gkvw.group_key_version_id,
               gkv.version,
               encode(gkvw.wrapped_group_key, 'base64')
          from public.group_key_vault_wrap gkvw
          join public.group_key_version gkv on gkv.id = gkvw.group_key_version_id
         where gkv.click_id = p_click_id
           and gkvw.account_id = v_account_id
         order by gkv.version;
end;
$$;

comment on function public.fetch_my_group_key_vault_wraps(uuid) is
    'ADR-0019 Option B — returns the caller''s own group-key vault wraps for a Click (opaque base64), all versions; is_member-gated.';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.put_group_key_vault_wrap(uuid, text)        from public, anon;
revoke execute on function public.fetch_my_group_key_vault_wraps(uuid)        from public, anon;

grant execute on function public.put_group_key_vault_wrap(uuid, text)         to authenticated;
grant execute on function public.fetch_my_group_key_vault_wraps(uuid)         to authenticated;
