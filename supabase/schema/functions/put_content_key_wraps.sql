-- public.put_content_key_wraps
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
-- put_content_key_wraps(person_id, wraps[])  [P]
--   Stores content-key wraps (vault and/or group) (§7.7). Guardian-gated.
--   wraps is a jsonb array; each element:
--     { "wrapped_under": "vault_key" | "group_key",
--       "group_key_version_id": <uuid|null>,    -- required iff group_key
--       "wrapped_content_key": "<base64 bytea>" }
--   Idempotent: a vault wrap replaces the person's single vault wrap; a group
--   wrap replaces the (person, group_key_version) wrap.
-- ---------------------------------------------------------------------------
create or replace function public.put_content_key_wraps(
    p_person_id uuid,
    p_wraps     jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_elem   jsonb;
    v_under  public.wrapped_under;
    v_gkv    uuid;
    v_count  integer := 0;
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'put_content_key_wraps: caller is not a guardian of %', p_person_id;
    end if;
    if p_wraps is null or jsonb_typeof(p_wraps) <> 'array' then
        raise exception 'put_content_key_wraps: wraps must be a jsonb array';
    end if;

    for v_elem in select * from jsonb_array_elements(p_wraps)
    loop
        v_under := (v_elem ->> 'wrapped_under')::public.wrapped_under;
        v_gkv   := nullif(v_elem ->> 'group_key_version_id', '')::uuid;

        if v_under = 'group_key' and v_gkv is null then
            raise exception 'put_content_key_wraps: group_key wrap requires group_key_version_id';
        end if;
        if v_under = 'vault_key' and v_gkv is not null then
            raise exception 'put_content_key_wraps: vault_key wrap must not carry group_key_version_id';
        end if;

        if v_under = 'vault_key' then
            -- One vault wrap per person: replace in place. The uniqueness is a
            -- PARTIAL unique index (0002), so the conflict target is the
            -- inferred (columns) WHERE <predicate>, not a named constraint.
            insert into public.content_key_wrap
                (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
            values
                (p_person_id, 'vault_key', null, decode(v_elem ->> 'wrapped_content_key', 'base64'))
            on conflict (person_id) where (wrapped_under = 'vault_key')
                do update set wrapped_content_key = excluded.wrapped_content_key;
        else
            -- One group wrap per (person, group_key_version): replace in place.
            insert into public.content_key_wrap
                (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
            values
                (p_person_id, 'group_key', v_gkv, decode(v_elem ->> 'wrapped_content_key', 'base64'))
            on conflict (person_id, group_key_version_id) where (wrapped_under = 'group_key')
                do update set wrapped_content_key = excluded.wrapped_content_key;
        end if;

        v_count := v_count + 1;
    end loop;

    return v_count;
end;
$$;

comment on function public.put_content_key_wraps(uuid, jsonb) is
    'data-model.md §7.7 [P] — stores a person''s content-key wraps (vault and/or group); opaque bytea, is_guardian-gated.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.put_content_key_wraps(uuid, jsonb)                              from public, anon;
grant execute on function public.put_content_key_wraps(uuid, jsonb)                               to authenticated;
