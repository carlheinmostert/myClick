-- public.fetch_my_group_key_vault_wraps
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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.fetch_my_group_key_vault_wraps(uuid)        from public, anon;
grant execute on function public.fetch_my_group_key_vault_wraps(uuid)         to authenticated;
