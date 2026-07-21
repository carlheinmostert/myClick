-- public.install_rotation_blob_reseals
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

-- EXECUTE posture, replayed in migration order. Never widen these.
REVOKE ALL ON FUNCTION public.install_rotation_blob_reseals(uuid,uuid,jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.install_rotation_blob_reseals(uuid,uuid,jsonb) TO authenticated;
