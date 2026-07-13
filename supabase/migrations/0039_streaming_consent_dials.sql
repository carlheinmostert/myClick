-- 0039_streaming_consent_dials.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625075024 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
--

-- 0032_streaming_consent_dials
-- Slice A of the myClick Streaming relay backend (post-v1.0, gated).
-- Pure schema, no RPCs. The mandatory-consent + server-visible routing dials.
-- Spec: data-model.md §4.4 ("The distribution flag on OptIn", "Click and Membership additions"),
--       PROTOCOL.md §11.3/§11.4. Additive + idempotent.

-- 1) optin.distribute — mandatory distribution consent, NO database default.
--    The optin table is populated, so we must: add NULLABLE -> backfill fail-closed (false)
--    -> SET NOT NULL -> ensure NO default. A direct NOT-NULL-no-default add would fail on
--    existing rows. The absence of a default is structural: every future write MUST supply
--    true or false (no silent default in either direction — data-model.md §4.4).
ALTER TABLE public.optin ADD COLUMN IF NOT EXISTS distribute boolean;

-- Backfill every pre-existing row fail-closed (sharing-off). Only rows still NULL, so re-running is a no-op.
UPDATE public.optin SET distribute = false WHERE distribute IS NULL;

-- Now it is safe to tighten to NOT NULL.
ALTER TABLE public.optin ALTER COLUMN distribute SET NOT NULL;

-- Defensively ensure NO default exists (idempotent — DROP DEFAULT is a no-op when absent).
ALTER TABLE public.optin ALTER COLUMN distribute DROP DEFAULT;

COMMENT ON COLUMN public.optin.distribute IS
  'data-model.md §4.4 / PROTOCOL.md §11.3 — distribution consent (myClick Streaming, post-v1.0). NOT NULL with NO database default: every write must supply true/false (mandatory-to-answer consent, no silent default). Guardian-set, mutable via set_distribution RPC. Separate dial from recognition consent (optin.state=approved): a child can be recognised-and-clear in the photographer copy yet blurred in every shared copy.';

-- 2) membership.receive_scope — server-visible plaintext routing field (NOT a biometric field).
--    The blind relay routes streamed-blob delivery by it (off / mine / all).
CREATE TYPE public.receive_scope AS ENUM ('off', 'mine', 'all');

ALTER TABLE public.membership
  ADD COLUMN IF NOT EXISTS receive_scope public.receive_scope NOT NULL DEFAULT 'off';

COMMENT ON COLUMN public.membership.receive_scope IS
  'data-model.md §4.4 / PROTOCOL.md §11.4 clause 3 — per-member-per-Click streaming receive preference (off/mine/all). Server-visible PLAINTEXT (unlike the biometric fields): the blind relay routes delivery by it. mine = blobs whose subject set intersects the caller guarded persons; all = every blob in the Click, subject to the Click-shape gate (symmetric family/peer: any member; asymmetric school: staff/admins only). Default off = fail-closed.';

-- 3) Click streaming columns.
ALTER TABLE public.click
  ADD COLUMN IF NOT EXISTS streaming_enabled boolean NOT NULL DEFAULT false;

ALTER TABLE public.click
  ADD COLUMN IF NOT EXISTS stream_ttl_days int NOT NULL DEFAULT 30;

-- CHECK 7..90; guard against a re-run leaving a duplicate constraint.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.click'::regclass AND conname = 'click_stream_ttl_days_range'
  ) THEN
    ALTER TABLE public.click
      ADD CONSTRAINT click_stream_ttl_days_range CHECK (stream_ttl_days BETWEEN 7 AND 90);
  END IF;
END $$;

COMMENT ON COLUMN public.click.streaming_enabled IS
  'data-model.md §4.4 — whether this Click streams at all (myClick Streaming, post-v1.0). Default false = off.';
COMMENT ON COLUMN public.click.stream_ttl_days IS
  'data-model.md §4.4 — the one retention window governing both the relay blob expiry and the parents in-app gallery (myclick-streaming.md §8). Default 30, range 7..90.';
