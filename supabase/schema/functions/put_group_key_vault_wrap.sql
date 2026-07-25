-- public.put_group_key_vault_wrap
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0054_group_key_vault_escrow.sql.
-- True-latest definition taken from 0054_group_key_vault_escrow.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.put_group_key_vault_wrap(uuid, text)        from public, anon;
grant execute on function public.put_group_key_vault_wrap(uuid, text)         to authenticated;
