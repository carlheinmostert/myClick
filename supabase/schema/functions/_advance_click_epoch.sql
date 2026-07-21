-- public._advance_click_epoch
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0040_distribution_revocation_and_epoch.sql.
-- True-latest definition taken from 0040_distribution_revocation_and_epoch.sql.

-- 2) _advance_click_epoch — atomic monotone increment under a row lock. Server/internal only.
--    Upserts the row if absent (first advance yields 1). Called inside withdraw_distribution later.
--    Grant NO EXECUTE to authenticated (mirror _audit_append: service_role + postgres only).
CREATE OR REPLACE FUNCTION public._advance_click_epoch(p_click_id uuid)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_epoch int;
BEGIN
  -- Upsert-and-increment atomically. The INSERT path creates-at-1 for a fresh Click;
  -- the ON CONFLICT path increments the existing row. The implicit row lock the upsert
  -- takes serialises concurrent advances, guaranteeing monotonicity.
  INSERT INTO public.click_distribution_epoch (click_id, epoch)
  VALUES (p_click_id, 1)
  ON CONFLICT (click_id)
  DO UPDATE SET epoch = public.click_distribution_epoch.epoch + 1
  RETURNING epoch INTO v_epoch;

  RETURN v_epoch;
END;
$$;

COMMENT ON FUNCTION public._advance_click_epoch(uuid) IS
  'PROTOCOL.md §11.3/§11.7 — atomically advance a Click distribution epoch and return the new value under a row lock (creates-at-1 for a fresh Click). Server/internal ONLY: called inside withdraw_distribution; NO authenticated EXECUTE (mirrors _audit_append). Monotone: never lowered.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- Lock down execute: revoke the default PUBLIC grant, then grant only to service_role + postgres.
REVOKE ALL ON FUNCTION public._advance_click_epoch(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public._advance_click_epoch(uuid) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION public._advance_click_epoch(uuid) TO service_role;
