-- 0029_fetch_my_person_vault_wrap.sql
--
-- HOME-CLICK-INDEPENDENT content-key recovery for an OWNED person — the read half of the
-- vault-key recovery path the lazy-migration name/age-band backfill needs.
--
-- WHY this exists (the bug it fixes). The display-name / age-band backfill (and the rename
-- path) re-seal a person's name under that person's CONTENT KEY, which the client recovers
-- on-device. Until now the ONLY recovery seam was `recoverContentKey`, which unwraps the
-- person's `.group` content-key wrap with a CLICK's group key, and the caller passed the
-- account's HOME (family) Click. When an account has a STALE / DUPLICATE / empty home family
-- Click (issue #337 left a leftover duplicate family Click that holds NO `.group` wrap for the
-- person — the person's `.group` wrap is under the OTHER family Click), `recoverContentKey`
-- finds no wrap and throws, the re-seal throws, the backfill is fail-soft, and the name is
-- NEVER sealed (server `person.display_name_ciphertext` stays null → "name not set yet"
-- forever).
--
-- THE FIX. An OWNED person ALWAYS has a `content_key_wrap` row with `wrapped_under = 'vault_key'`
-- — the owner's self-access wrap, written at enrolment (`put_content_key_wraps`, 0009 /
-- PROTOCOL.md §4.1 step 7, §6.3). The vault key is per-account, escrowed in iCloud Keychain
-- (PROTOCOL.md §3.1/§10), and is home-Click-INDEPENDENT — always available to the owner on
-- every device they sign into. So the client can recover the content key from the VAULT wrap
-- and ignore the duplicate-family-Click cruft entirely.
--
-- WHAT this RPC returns. Exactly the opaque `vault_key` wrap bytes for ONE owned person, as
-- base64 — never a plaintext, never a group key, never an embedding. The client unwraps it
-- on-device with the account's vault key (the SAME `VaultCryptoService.unwrapContentKeyFromVault`
-- that already opens the owner's own embeddings + age band), recovering the identical content key
-- ("one embedding, many locks", §6.3) — never re-minted, just recovered a more reliable way.
--
-- GATE. GUARDIANSHIP-gated (`is_guardian`), the SAME predicate `put_content_key_wraps` uses to
-- write the wrap (0009): only the owner / a guardian of the person may read back their own
-- person's vault wrap. A non-guardian gets a hard error (never another account's wrap). This
-- matches the owner-private nature of the vault wrap (data-model.md §4.2): it is the account's
-- own datum, fetched back for the account's own re-seal.
--
-- NO new key material, NO new column, NO data change. The `content_key_wrap` table and the
-- `vault_key` wrap already exist (0002 / 0009); this only adds a read that the write side never
-- had a counterpart for.

-- ---------------------------------------------------------------------------
-- fetch_my_person_vault_wrap(person_id)  [P]
--   Returns the owned person's vault-key content-key wrap (opaque base64), or NULL when the
--   person has no vault wrap (an unconverted/foreign row). is_guardian-gated.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_my_person_vault_wrap(p_person_id uuid)
returns text   -- base64 of the vault_key wrapped_content_key, or null if none
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_wrap bytea;
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'fetch_my_person_vault_wrap: caller is not a guardian of %', p_person_id;
    end if;

    select ckw.wrapped_content_key
      into v_wrap
      from public.content_key_wrap ckw
     where ckw.person_id = p_person_id
       and ckw.wrapped_under = 'vault_key'
     limit 1;   -- the partial unique index guarantees at most one vault wrap per person (0002)

    if v_wrap is null then
        return null;   -- no vault wrap (unconverted/foreign person) → caller falls back
    end if;
    return encode(v_wrap, 'base64');
end;
$$;

comment on function public.fetch_my_person_vault_wrap(uuid) is
    'data-model.md §7.7 [P] — returns an owned person''s vault-key content-key wrap (opaque base64) for home-Click-independent content-key recovery; is_guardian-gated.';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.fetch_my_person_vault_wrap(uuid) from public, anon;
grant execute on function public.fetch_my_person_vault_wrap(uuid) to authenticated;
