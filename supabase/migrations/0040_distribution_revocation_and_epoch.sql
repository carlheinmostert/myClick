-- 0040_distribution_revocation_and_epoch.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625075101 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
--

-- 0033_distribution_revocation_and_epoch
-- Slice B of the myClick Streaming relay backend (post-v1.0, gated).
-- The standing-withdrawal correctness core: one monotone per-Click epoch number space
-- shared by a blob's consent_epoch and a person's revoked_epoch.
-- Spec: data-model.md §4.4 ("The distribution-revoked marker"),
--       PROTOCOL.md §11.3 / §11.4 clause 5 / §11.7.
-- Additive + idempotent. RLS deny-all + NO client grants on both new tables.

-- 1) click_distribution_epoch — the single monotone per-Click epoch counter.
--    One row per Click; epoch starts at 0 (an un-advanced Click). A blob stamps this counter
--    at seal (consent_epoch); a withdrawal advances it and records the new value into the
--    withdrawing person's marker. The gate denies when person.revoked_epoch > blob.consent_epoch.
CREATE TABLE IF NOT EXISTS public.click_distribution_epoch (
  click_id uuid PRIMARY KEY REFERENCES public.click(id) ON DELETE CASCADE,
  epoch    int NOT NULL DEFAULT 0
);

COMMENT ON TABLE public.click_distribution_epoch IS
  'data-model.md §4.4 / PROTOCOL.md §11.3 — the single monotone per-Click distribution epoch counter (myClick Streaming, post-v1.0). One number space shared by a StreamBlob.consent_epoch (stamped at seal) and a DistributionRevocation.revoked_epoch (recorded at withdrawal). Advanced only by the _advance_click_epoch SECURITY DEFINER helper. Metadata-only, server-blind: a click_id and a monotone integer, never a key/face/name.';
COMMENT ON COLUMN public.click_distribution_epoch.epoch IS
  'Monotone per-Click counter. 0 = un-advanced. _advance_click_epoch increments and returns the new value under a row lock.';

ALTER TABLE public.click_distribution_epoch ENABLE ROW LEVEL SECURITY;
-- Deny-all: RLS enabled with NO policy denies all client access. Belt-and-braces, also strip
-- the blanket Supabase role grants so there is "no client grant of any kind" (brief Slice B).
REVOKE ALL ON public.click_distribution_epoch FROM anon, authenticated;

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

-- Lock down execute: revoke the default PUBLIC grant, then grant only to service_role + postgres.
REVOKE ALL ON FUNCTION public._advance_click_epoch(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public._advance_click_epoch(uuid) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION public._advance_click_epoch(uuid) TO service_role;

-- 3) distribution_revocation — the per-(person,click) standing distribution-revoked marker.
--    Absence of a row = implicit revoked epoch 0 (never withdrawn). Metadata-only, server-blind.
CREATE TABLE IF NOT EXISTS public.distribution_revocation (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  person_id     uuid NOT NULL REFERENCES public.person(id) ON DELETE CASCADE,
  click_id      uuid NOT NULL REFERENCES public.click(id) ON DELETE CASCADE,
  revoked_epoch int  NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT distribution_revocation_person_click_uniq UNIQUE (person_id, click_id)
);

COMMENT ON TABLE public.distribution_revocation IS
  'data-model.md §4.4 / PROTOCOL.md §11.4 clause 5 / §11.7 — the server-visible per-(person_id,click_id) distribution-revoked marker the standing withdrawal gate enforces (myClick Streaming, post-v1.0). ABSENCE = implicit revoked epoch 0 (never withdrawn). The gate denies a blob when person.revoked_epoch > blob.consent_epoch. Monotone: a withdrawal advances the Click epoch and records it here; re-enabling distribution NEVER lowers/clears it (forward-only, no reach-back). Metadata-only, server-blind: a (person_id,click_id) pair and a monotone integer, never a key/face/name.';
COMMENT ON COLUMN public.distribution_revocation.revoked_epoch IS
  'The value of the Click monotone epoch counter recorded at the withdrawal (drawn from click_distribution_epoch via _advance_click_epoch). Monotone, never lowered.';

ALTER TABLE public.distribution_revocation ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.distribution_revocation FROM anon, authenticated;
