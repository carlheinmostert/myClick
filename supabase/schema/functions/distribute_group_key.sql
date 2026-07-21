-- public.distribute_group_key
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
-- distribute_group_key(click_id, version, member_wraps[])  [P]
--   Distributes a group-key version on admit (§7.7). Admin-gated. Ensures the
--   GroupKeyVersion row for (click, version) exists, then stores one
--   GroupKeyWrap per member.
--   member_wraps is a jsonb array; each element:
--     { "account_id": <uuid>, "wrapped_group_key": "<base64 bytea>" }
--   Idempotent on (version, account).
-- ---------------------------------------------------------------------------
create or replace function public.distribute_group_key(
    p_click_id     uuid,
    p_version      integer,
    p_member_wraps jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_gkv_id uuid;
    v_elem   jsonb;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'distribute_group_key: caller is not an admin of %', p_click_id;
    end if;
    if p_member_wraps is null or jsonb_typeof(p_member_wraps) <> 'array' then
        raise exception 'distribute_group_key: member_wraps must be a jsonb array';
    end if;

    -- Ensure the version row (idempotent on the unique (click, version)).
    insert into public.group_key_version (click_id, version)
    values (p_click_id, p_version)
    on conflict (click_id, version) do nothing;

    select id into v_gkv_id
      from public.group_key_version
     where click_id = p_click_id and version = p_version;

    for v_elem in select * from jsonb_array_elements(p_member_wraps)
    loop
        insert into public.group_key_wrap (group_key_version_id, account_id, wrapped_group_key)
        values (
            v_gkv_id,
            (v_elem ->> 'account_id')::uuid,
            decode(v_elem ->> 'wrapped_group_key', 'base64')
        )
        on conflict (group_key_version_id, account_id) do update
            set wrapped_group_key = excluded.wrapped_group_key;
    end loop;

    return v_gkv_id;
end;
$$;

comment on function public.distribute_group_key(uuid, integer, jsonb) is
    'data-model.md §7.7 [P] — distributes a group-key version on admit (per-member wraps); is_admin-gated, opaque bytea.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.distribute_group_key(uuid, integer, jsonb)                      from public, anon;
grant execute on function public.distribute_group_key(uuid, integer, jsonb)                       to authenticated;
