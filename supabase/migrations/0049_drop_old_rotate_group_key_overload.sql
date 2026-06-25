-- Streaming relay. Applied via Supabase MCP on the staging branch (2026-06-25); exported to the repo for the audit trail.
-- Original MCP name: 0042a_drop_old_rotate_group_key_overload. Reflects the schema live on the Supabase staging branch.

-- 0042a: Adding the optional p_blob_reseals param to rotate_group_key created a NEW 8-arg
-- function alongside the original 7-arg one (CREATE OR REPLACE only replaces an identical
-- signature). Two overloads make a 7-arg call AMBIGUOUS. Drop the old 7-arg overload; the
-- 8-arg version serves every existing 7-arg caller identically via p_blob_reseals DEFAULT '[]'.
DROP FUNCTION IF EXISTS public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid);

-- Re-assert the grant posture on the surviving 8-arg function (matches the rest of the family).
REVOKE ALL ON FUNCTION public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rotate_group_key(uuid, integer, integer, jsonb, jsonb, jsonb, uuid, jsonb) TO authenticated;
