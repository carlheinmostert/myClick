-- 0041_stream_blob_core.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625075721 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
--

-- =============================================================================
-- 0034_stream_blob_core  (Slice C — streaming relay blob storage)
-- data-model.md §4.4 / PROTOCOL.md §11.3 / §11.9
-- Schema only. NO blob-serving RPCs (those are Slice D).
-- Deny-all: RLS enabled, no policy, REVOKE ALL from anon/authenticated
-- (matching Slice B's distribution_revocation / click_distribution_epoch posture).
-- Additive + idempotent.
-- =============================================================================

-- ---- The per-blob CAS state enum (PROTOCOL §11.9) -----------------------------
-- Monotone: live -> superseded, live -> shredded, superseded -> shredded.
-- No return to live. Monotonicity is enforced in the Slice-D RPC CAS, not a CHECK
-- (a CHECK cannot see the prior value).
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_type t
    WHERE t.typname = 'stream_blob_state'
      AND t.typnamespace = 'public'::regnamespace
  ) THEN
    CREATE TYPE public.stream_blob_state AS ENUM ('live', 'superseded', 'shredded');
  END IF;
END $$;

-- ---- stream_blob --------------------------------------------------------------
-- One shared-copy ciphertext blob on the relay. One blob = one Click.
-- The bytes live in Storage (storage_path); the row carries metadata + the wrap.
CREATE TABLE IF NOT EXISTS public.stream_blob (
  id                       uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  -- The Click this blob belongs to.
  click_id                 uuid NOT NULL REFERENCES public.click(id),

  -- The GroupKeyVersion the per-blob key (wrapped_blob_key) is wrapped under,
  -- so a member knows which group-key generation unwraps it.
  group_key_version_id     uuid NOT NULL REFERENCES public.group_key_version(id),

  -- The photographer account that published the blob.
  uploaded_by              uuid NOT NULL REFERENCES public.account(id),
  uploaded_at              timestamptz NOT NULL DEFAULT now(),

  -- uploaded_at + the Click's stream TTL. A withdrawal re-publish successor
  -- INHERITS the predecessor's expires_at (never a fresh TTL) — PROTOCOL §11.12(c).
  expires_at               timestamptz NOT NULL,

  -- The object-storage key for the ciphertext bytes.
  storage_path             text NOT NULL,

  -- The per-blob content key wrapped under group_key_version_id.
  -- Crypto-shred = set NULL + delete the object (so it is nullable).
  wrapped_blob_key         bytea,

  -- The complete, monotone subject face bounding-box set, sealed under the group
  -- key, for withdrawal re-blur (carries EVERY recognised subject, including ones
  -- already blurred; never pruned on re-publish) — PROTOCOL §11.3.
  face_regions_ciphertext  bytea NOT NULL,

  -- The Click's monotone distribution epoch AT THE INSTANT this blob was sealed.
  -- The standing withdrawal gate compares it against each subject's revoked_epoch
  -- (deny when person.revoked_epoch > blob.consent_epoch) — PROTOCOL §11.3/§11.4.
  consent_epoch            int NOT NULL,

  -- The per-blob optimistic-concurrency / compare-and-set serialiser: a
  -- monotonically increasing mutation counter, bumped by the relay on each
  -- accepted mutation — PROTOCOL §11.9.
  version                  int NOT NULL DEFAULT 0,

  -- The per-blob CAS state. Liveness is `state = 'live'` (NOT shredded_at IS NULL):
  -- gating on the live state is what closes the supersede window — PROTOCOL §11.4 cl.4 / §11.9.
  state                    public.stream_blob_state NOT NULL DEFAULT 'live',

  -- Set when the blob is crypto-shredded.
  shredded_at              timestamptz
);

-- Routing / liveness indexes.
CREATE INDEX IF NOT EXISTS stream_blob_click_state_idx
  ON public.stream_blob (click_id, state);

-- Partial index over only live blobs — the hot delivery path filters on state='live'.
CREATE INDEX IF NOT EXISTS stream_blob_live_idx
  ON public.stream_blob (click_id)
  WHERE state = 'live';

-- ---- stream_blob_subject ------------------------------------------------------
-- The routing tags: which recognised children are present in a blob — the
-- COMPLETE subject set (sharing-on/clear AND already-blurred sharing-off), so a
-- LATER co-subject withdrawal can still be gated and re-blurred — PROTOCOL §11.3.
-- One row per (blob, person). Opaque person ids, never a face, never a name.
CREATE TABLE IF NOT EXISTS public.stream_blob_subject (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  blob_id    uuid NOT NULL REFERENCES public.stream_blob(id) ON DELETE CASCADE,
  person_id  uuid NOT NULL REFERENCES public.person(id),
  CONSTRAINT stream_blob_subject_unique UNIQUE (blob_id, person_id)
);

-- (blob_id) lookup on the subjects table (the per-blob subject fan-out).
CREATE INDEX IF NOT EXISTS stream_blob_subject_blob_idx
  ON public.stream_blob_subject (blob_id);

-- ---- Deny-all posture (defense-in-depth) --------------------------------------
-- RLS enabled, NO policy => no client (anon/authenticated) row is ever visible
-- or writable. All real access lands later via SECURITY DEFINER RPCs (Slice D),
-- which run privileged and bypass RLS. REVOKE mirrors Slice B exactly.
ALTER TABLE public.stream_blob          ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stream_blob_subject  ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.stream_blob          FROM anon, authenticated;
REVOKE ALL ON public.stream_blob_subject  FROM anon, authenticated;

COMMENT ON TABLE public.stream_blob IS
  'Slice C (post-v1.0 streaming). One shared-copy ciphertext blob on the blind relay; one blob = one Click. Bytes live in Storage (storage_path); row holds metadata + the group-key-wrapped per-blob key. Liveness is state=live. Deny-all (RLS, no policy, no client grant); real access via Slice-D SECURITY DEFINER RPCs. data-model §4.4 / PROTOCOL §11.3/§11.9.';
COMMENT ON TABLE public.stream_blob_subject IS
  'Slice C. The COMPLETE per-blob subject set (sharing-on AND already-blurred), one row per (blob, person), so a later co-subject withdrawal can still be gated/re-blurred. Opaque person ids only. Deny-all. PROTOCOL §11.3.';
COMMENT ON COLUMN public.stream_blob.consent_epoch IS
  'The Click distribution epoch at seal. Standing gate denies when subject.revoked_epoch > this. PROTOCOL §11.3/§11.4.';
COMMENT ON COLUMN public.stream_blob.state IS
  'Per-blob CAS state. Monotone (live->superseded/shredded, superseded->shredded); enforced in the RPC CAS, not a CHECK. Liveness = state=live. PROTOCOL §11.9.';
