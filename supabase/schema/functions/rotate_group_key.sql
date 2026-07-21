-- public.rotate_group_key
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0009_key_distribution.sql, 0031_group_key_rotation_reseal_and_revoke.sql, 0049_rotation_reseal_stream_blobs.sql.
-- True-latest definition taken from 0049_rotation_reseal_stream_blobs.sql.

-- ---------------------------------------------------------------------------
-- (4) EXTEND rotate_group_key with the optional trailing p_blob_reseals jsonb DEFAULT '[]'.
--     Body is the EXACT Slice-pre-H definition (search_path '', fully-qualified) with the
--     core unchanged; the ONLY addition is, AFTER the core re-seal completes, a guarded
--     call into _install_blob_reseals for any inline page supplied. Empty array => no-op =>
--     byte-identical to today. (The function is created with its full original arg list so
--     the new optional param appends without breaking existing 7-arg callers.)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.rotate_group_key(
  p_click_id uuid,
  p_expected_version integer,
  p_new_version integer,
  p_member_wraps jsonb,
  p_rewrapped_content_keys jsonb DEFAULT '[]'::jsonb,
  p_name_reseals jsonb DEFAULT '{}'::jsonb,
  p_removed_account_id uuid DEFAULT NULL::uuid,
  p_blob_reseals jsonb DEFAULT '[]'::jsonb
) RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_current_max     integer;
    v_new_gkv_id      uuid;
    v_elem            jsonb;
    v_click_name_b64  text;
    v_member          jsonb;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'rotate_group_key: caller is not an admin of %', p_click_id;
    end if;
    if p_member_wraps is null or jsonb_typeof(p_member_wraps) <> 'array' then
        raise exception 'rotate_group_key: member_wraps must be a jsonb array';
    end if;
    if p_new_version <= p_expected_version then
        raise exception 'rotate_group_key: new_version (%) must be greater than expected_version (%)',
            p_new_version, p_expected_version;
    end if;

    select max(version) into v_current_max
      from public.group_key_version where click_id = p_click_id;
    if coalesce(v_current_max, 0) <> p_expected_version then
        raise exception 'rotate_group_key: stale rotation -- expected version % but current is % (refetch and retry)',
            p_expected_version, coalesce(v_current_max, 0)
            using errcode = '40001';
    end if;

    insert into public.group_key_version (click_id, version)
    values (p_click_id, p_new_version)
    returning id into v_new_gkv_id;

    for v_elem in select * from jsonb_array_elements(p_member_wraps)
    loop
        insert into public.group_key_wrap (group_key_version_id, account_id, wrapped_group_key)
        values (v_new_gkv_id, (v_elem ->> 'account_id')::uuid, decode(v_elem ->> 'wrapped_group_key', 'base64'))
        on conflict (group_key_version_id, account_id) do update
            set wrapped_group_key = excluded.wrapped_group_key;
    end loop;

    for v_elem in select * from jsonb_array_elements(p_rewrapped_content_keys)
    loop
        insert into public.content_key_wrap (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
        values ((v_elem ->> 'person_id')::uuid, 'group_key', v_new_gkv_id, decode(v_elem ->> 'wrapped_content_key', 'base64'))
        on conflict (person_id, group_key_version_id) where (wrapped_under = 'group_key')
            do update set wrapped_content_key = excluded.wrapped_content_key;
    end loop;

    v_click_name_b64 := nullif(p_name_reseals ->> 'click_name', '');
    if v_click_name_b64 is not null then
        update public.click set name_ciphertext = decode(v_click_name_b64, 'base64') where id = p_click_id;
    end if;

    if jsonb_typeof(p_name_reseals -> 'members') = 'array' then
        for v_member in select * from jsonb_array_elements(p_name_reseals -> 'members')
        loop
            update public.membership
               set member_name_ciphertext = decode(v_member ->> 'name_ciphertext', 'base64'),
                   member_name_version     = coalesce((v_member ->> 'name_version')::int, coalesce(member_name_version, 0) + 1)
             where click_id   = p_click_id
               and account_id = (v_member ->> 'account_id')::uuid
               and state      = 'active'
               and (v_member ->> 'name_ciphertext') is not null
               and length(trim(v_member ->> 'name_ciphertext')) > 0;
        end loop;
    end if;

    update public.invite set revoked_at = now() where click_id = p_click_id and revoked_at is null;

    if p_removed_account_id is not null then
        delete from public.group_key_wrap gkw
         using public.group_key_version gkv
         where gkw.group_key_version_id = gkv.id
           and gkv.click_id   = p_click_id
           and gkw.account_id = p_removed_account_id;
    end if;

    update public.click set needs_rotation = false where id = p_click_id and needs_rotation;

    -- ***SLICE H ADDITION***: the CORE re-seal above has committed its work into this
    -- transaction; the new group key is fully installed and usable. ONLY NOW, and only if
    -- an inline blob page was supplied, do we install blob re-seals. Empty array (every
    -- v1.0 caller, and any zero-blob Click) => this is a pure no-op and rotation is
    -- byte-identical to before. School scale passes [] here and drains via
    -- install_rotation_blob_reseals instead, so the core is never held hostage (§11.13).
    if p_blob_reseals is not null and jsonb_typeof(p_blob_reseals) = 'array'
       and jsonb_array_length(p_blob_reseals) > 0 then
        perform public._install_blob_reseals(p_click_id, v_new_gkv_id, p_blob_reseals);
    end if;

    return v_new_gkv_id;
end;
$function$;

comment on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid) is
    'data-model.md §7.7 / §9.6, PROTOCOL.md §6.4/§6.5/§9 [P] — rotates the Click group key on member removal/leave: mints v+1, installs the new-key wraps for REMAINING members only, re-wraps roster content keys, RE-SEALS the group-key-sealed PII (click name + member names) under v+1, REVOKES live invites, and DELETES the removed member''s wraps. Optimistic concurrency on expected_version; is_admin-gated; atomic. The admin device performs all crypto (the server holds no key).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb)          from public, anon;
grant execute on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb)           to authenticated;
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid) from public, anon;
grant  execute on function public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid) to authenticated;
-- Re-assert the grant posture on the surviving 8-arg function (matches the rest of the family).
REVOKE ALL ON FUNCTION public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid, jsonb) TO authenticated;
