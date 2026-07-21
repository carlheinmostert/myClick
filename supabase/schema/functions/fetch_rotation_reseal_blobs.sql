-- public.fetch_rotation_reseal_blobs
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

-- EXECUTE posture, replayed in migration order. Never widen these.
REVOKE ALL ON FUNCTION public.fetch_rotation_reseal_blobs(uuid,uuid,uuid,int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fetch_rotation_reseal_blobs(uuid,uuid,uuid,int) TO authenticated;
