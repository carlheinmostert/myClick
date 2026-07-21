-- public.fetch_account_pubkey
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0009_key_distribution.sql.
-- True-latest definition taken from 0009_key_distribution.sql.

-- ---------------------------------------------------------------------------
-- fetch_account_pubkey(account_id)  [P]
--   Returns a public key, to wrap a group key for a new member (§7.7). The
--   identity public key is NOT a secret — it is the wrap target. Returned as
--   opaque base64. ASSUMPTION: §8.2 names no predicate for this fetch; a public
--   key is public by construction, so the gate is simply "authenticated" (any
--   logged-in account may fetch a pubkey to wrap a key for that account). The
--   private key never leaves the Enclave, so exposing the public key is safe.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_account_pubkey(p_account_id uuid)
returns text   -- base64 of identity_public_key, or null if unpublished
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_pubkey bytea;
begin
    if auth.uid() is null then
        raise exception 'fetch_account_pubkey: no authenticated principal';
    end if;
    select identity_public_key into v_pubkey
      from public.account where id = p_account_id and closed_at is null;
    if v_pubkey is null then
        return null;   -- account unknown or no published key yet
    end if;
    return encode(v_pubkey, 'base64');
end;
$$;

comment on function public.fetch_account_pubkey(uuid) is
    'data-model.md §7.7 [P] — returns an account''s identity public key (the wrap target; public by construction).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.fetch_account_pubkey(uuid)                                      from public, anon;
grant execute on function public.fetch_account_pubkey(uuid)                                       to authenticated;
