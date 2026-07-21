-- public.fetch_my_group_key_wraps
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
-- fetch_my_group_key_wraps(click_id)  [P]
--   Returns the wraps for the calling member (§7.7). Member-gated. Returns the
--   caller's GroupKeyWrap rows across all of the Click's versions, as opaque
--   base64 bytea — the caller's Secure Enclave unwraps them.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_my_group_key_wraps(p_click_id uuid)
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
        raise exception 'fetch_my_group_key_wraps: caller is not a member of %', p_click_id;
    end if;

    return query
        select gkw.group_key_version_id,
               gkv.version,
               encode(gkw.wrapped_group_key, 'base64')
          from public.group_key_wrap gkw
          join public.group_key_version gkv on gkv.id = gkw.group_key_version_id
         where gkv.click_id = p_click_id
           and gkw.account_id = v_account_id
         order by gkv.version;
end;
$$;

comment on function public.fetch_my_group_key_wraps(uuid) is
    'data-model.md §7.7 [P] — returns the caller''s group-key wraps for a Click (opaque base64); is_member-gated.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.fetch_my_group_key_wraps(uuid)                                  from public, anon;
grant execute on function public.fetch_my_group_key_wraps(uuid)                                   to authenticated;
