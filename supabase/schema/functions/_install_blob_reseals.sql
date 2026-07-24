-- public._install_blob_reseals
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0049_rotation_reseal_stream_blobs.sql.
-- True-latest definition taken from 0049_rotation_reseal_stream_blobs.sql.

-- ---------------------------------------------------------------------------
-- (2) INSTALL (internal helper): apply one page of re-wrapped blob keys + re-sealed
--     face-region sidecars, each under its OWN per-blob CAS. SECURITY DEFINER, NO
--     authenticated EXECUTE (called only from the two rotation RPCs that invoke it, both already is_admin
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

-- EXECUTE posture, replayed in migration order. Never widen these.
REVOKE ALL ON FUNCTION public._install_blob_reseals(uuid,uuid,jsonb) FROM PUBLIC, anon, authenticated;
