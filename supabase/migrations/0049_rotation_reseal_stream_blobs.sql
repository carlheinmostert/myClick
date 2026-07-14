-- 0049_rotation_reseal_stream_blobs.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625092147 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
-- Merged follow-on (staging version 20260625092212): drop_old_rotate_group_key_overload (immediate follow-on).
--

-- 0042_rotation_reseal_stream_blobs  (Slice H)
-- Group-key rotation now re-seals in-flight stream blobs for the REMAINING members.
-- PROTOCOL.md §11.6 / §11.10 / §11.13; data-model §7.10 / §10.3a.
--
-- CONSERVATISM (this is LIVE v1.0 rotation machinery):
--  * rotate_group_key gains ONE new trailing parameter p_blob_reseals jsonb DEFAULT '[]'.
--    Every existing v1.0 caller (which passes no blob re-seals) hits the default empty
--    array and the function runs BYTE-IDENTICALLY to before — the core group-key/roster/
--    name/removed-member re-seal is unchanged and commits exactly as it did. A Click with
--    ZERO stream blobs therefore rotates with no behavioural change whatsoever.
--  * The core re-seal commits FIRST in the body, BEFORE any blob work (§11.13: the new
--    group key must not be held hostage to the blob backlog). For a small inline batch the
--    blob installs ride the same transaction; for school scale the device passes an empty
--    array here (core commits) and drains the backlog via the separate, resumable, paged
--    install_rotation_blob_reseals RPC below.
--  * Each blob install is under its OWN per-blob CAS: state='live' AND
--    group_key_version_id = old. A blob already re-sealed (its gkv is now the new version)
--    fails the CAS as a safe no-op skip — which is exactly what makes the batch resumable.
--  * A shredded/superseded blob is never 'live' so it is skipped (no key to re-wrap).

-- ---------------------------------------------------------------------------
-- (1) READ: a bounded, resumable page of unshredded (state='live') blobs for the rotating
--     admin's device to re-wrap. Companion to fetch_rotation_reseal_inputs (which keeps its
--     member-shaped result byte-for-byte; bolting blob columns onto that member result set
--     would risk the v1.0 rotation read, so the blob page is its own function in the same
--     read family). is_admin-gated, ordered by id, keyset-paginated by p_after.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fetch_rotation_reseal_blobs(
  p_click_id uuid,
  p_old_group_key_version_id uuid,
  p_after uuid DEFAULT NULL,
  p_limit int DEFAULT 200
) RETURNS TABLE(
  blob_id uuid,
  group_key_version_id uuid,
  wrapped_blob_key_b64 text,
  face_regions_ciphertext_b64 text,
  version integer
)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select sb.id,
         sb.group_key_version_id,
         encode(sb.wrapped_blob_key, 'base64'),
         encode(sb.face_regions_ciphertext, 'base64'),
         sb.version
  from public.stream_blob sb
  where sb.click_id = p_click_id
    and sb.state = 'live'                               -- unshredded only
    and sb.group_key_version_id = p_old_group_key_version_id  -- not yet re-sealed (resumable skip)
    and (p_after is null or sb.id > p_after)
    and public.is_admin(p_click_id)                     -- rotating admin only
  order by sb.id
  limit least(greatest(coalesce(p_limit, 200), 1), 1000);
$function$;
REVOKE ALL ON FUNCTION public.fetch_rotation_reseal_blobs(uuid,uuid,uuid,int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fetch_rotation_reseal_blobs(uuid,uuid,uuid,int) TO authenticated;

-- ---------------------------------------------------------------------------
-- (2) INSTALL (internal helper): apply one page of re-wrapped blob keys + re-sealed
--     face-region sidecars, each under its OWN per-blob CAS. SECURITY DEFINER, NO
--     authenticated EXECUTE (called only from the two RPCs below, both already is_admin
--     gated). Returns the count of blobs actually installed (CAS-matched). The REMAINING-
--     members-only property is structural: the blob's per-blob content key is wrapped under
--     the GROUP key, and the new group_key_version's wraps were minted (by rotate_group_key)
--     for remaining members only with the removed account excluded — so re-pointing a blob
--     at the new gkv hands it to exactly the remaining roster. The leaver is excluded by the
--     same group-key exclusion, here as for embeddings; no per-blob leaver predicate needed.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._install_blob_reseals(
  p_click_id uuid,
  p_new_group_key_version_id uuid,
  p_blob_reseals jsonb
) RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_elem      jsonb;
  v_blob_id   uuid;
  v_old_gkv   uuid;
  v_exp_ver   int;
  v_installed int := 0;
  v_n         int;
begin
  if p_blob_reseals is null or jsonb_typeof(p_blob_reseals) <> 'array' then
    return 0;
  end if;

  -- Validate the target gkv belongs to this Click (defence in depth; the callers are
  -- is_admin-gated and pass a gkv they just minted/own, but never trust the argument).
  if not exists (
    select 1 from public.group_key_version gkv
    where gkv.id = p_new_group_key_version_id and gkv.click_id = p_click_id
  ) then
    raise exception '_install_blob_reseals: new gkv % does not belong to click %',
      p_new_group_key_version_id, p_click_id
      using errcode = '22023';
  end if;

  for v_elem in select * from jsonb_array_elements(p_blob_reseals)
  loop
    v_blob_id := (v_elem ->> 'blob_id')::uuid;
    v_old_gkv := (v_elem ->> 'expected_group_key_version_id')::uuid;
    v_exp_ver := nullif(v_elem ->> 'expected_version','')::int;  -- optional extra guard

    -- Per-blob CAS: only a blob still 'live' AND still under the OLD gkv is re-sealed.
    -- A blob already re-sealed (gkv now = new) does not match and is silently skipped —
    -- this is the resumable-batch skip. A shredded/superseded blob is not 'live' and is
    -- skipped. An optional expected_version, if supplied, further pins the row.
    update public.stream_blob sb
       set wrapped_blob_key      = decode(v_elem ->> 'wrapped_blob_key', 'base64'),
           face_regions_ciphertext = decode(v_elem ->> 'face_regions_ciphertext', 'base64'),
           group_key_version_id   = p_new_group_key_version_id,
           version                = sb.version + 1
     where sb.id = v_blob_id
       and sb.click_id = p_click_id
       and sb.state = 'live'
       and sb.group_key_version_id = v_old_gkv
       and (v_exp_ver is null or sb.version = v_exp_ver);
    get diagnostics v_n = row_count;
    v_installed := v_installed + v_n;
  end loop;

  return v_installed;
end;
$function$;
REVOKE ALL ON FUNCTION public._install_blob_reseals(uuid,uuid,jsonb) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- (3) STANDALONE resumable drain: install a page of blob re-seals AFTER the core rotation
--     committed. is_admin-gated. This is the school-scale path (§11.13) — the device calls
--     rotate_group_key with empty p_blob_reseals (core commits, new key usable immediately),
--     then loops fetch_rotation_reseal_blobs -> install_rotation_blob_reseals page by page.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.install_rotation_blob_reseals(
  p_click_id uuid,
  p_new_group_key_version_id uuid,
  p_blob_reseals jsonb
) RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_installed int;
begin
  if not public.is_admin(p_click_id := p_click_id) then
    raise exception 'install_rotation_blob_reseals: caller is not an admin of %', p_click_id
      using errcode = '42501';
  end if;
  v_installed := public._install_blob_reseals(p_click_id, p_new_group_key_version_id, p_blob_reseals);
  return v_installed;
end;
$function$;
REVOKE ALL ON FUNCTION public.install_rotation_blob_reseals(uuid,uuid,jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.install_rotation_blob_reseals(uuid,uuid,jsonb) TO authenticated;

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
$function$;;

-- ===========================================================================
-- Merged follow-on from staging version 20260625092212:
-- drop_old_rotate_group_key_overload (immediate follow-on)
-- ===========================================================================

-- 0042a: Adding the optional p_blob_reseals param to rotate_group_key created a NEW 8-arg
-- function alongside the original 7-arg one (CREATE OR REPLACE only replaces an identical
-- signature). Two overloads make a 7-arg call AMBIGUOUS. Drop the old 7-arg overload; the
-- 8-arg version serves every existing 7-arg caller identically via p_blob_reseals DEFAULT '[]'.
DROP FUNCTION IF EXISTS public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid);

-- Re-assert the grant posture on the surviving 8-arg function (matches the rest of the family).
REVOKE ALL ON FUNCTION public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid, jsonb) TO authenticated;
