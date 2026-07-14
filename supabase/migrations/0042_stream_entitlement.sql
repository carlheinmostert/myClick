-- 0042_stream_entitlement.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625075744 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
--

-- =============================================================================
-- 0035_stream_entitlement  (Slice C — streaming receive entitlement)
-- data-model.md §4.4 / PROTOCOL.md §11.4
-- The source-agnostic, per-account receive gate the relay checks at download.
-- Schema only. NO blob-serving / trial-bootstrap RPCs (those are Slice D).
-- Deny-all: RLS enabled, no policy, REVOKE ALL from anon/authenticated.
-- Additive + idempotent.
-- =============================================================================

-- ---- Entitlement status enum --------------------------------------------------
-- 'none' is the LATENT-TRIAL state (trial never started): itself deliverable.
-- The first authorized fetch flips none -> trial in Slice D — not here.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_type t
    WHERE t.typname = 'stream_entitlement_status'
      AND t.typnamespace = 'public'::regnamespace
  ) THEN
    CREATE TYPE public.stream_entitlement_status AS ENUM ('active', 'trial', 'lapsed', 'none');
  END IF;
END $$;

-- ---- Entitlement source enum --------------------------------------------------
-- The relay reads STATUS, not source — the delivery gate is source-agnostic.
-- Source is informational/audit. NULL until an entitlement is granted.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_type t
    WHERE t.typname = 'stream_entitlement_source'
      AND t.typnamespace = 'public'::regnamespace
  ) THEN
    CREATE TYPE public.stream_entitlement_source AS ENUM (
      'own_subscription', 'family_shared', 'trial', 'school_sponsored'
    );
  END IF;
END $$;

-- ---- stream_entitlement -------------------------------------------------------
-- Per-account (PK == account_id, so structurally one row per account).
CREATE TABLE IF NOT EXISTS public.stream_entitlement (
  -- The principal. PK + FK to account: exactly one entitlement row per account.
  account_id          uuid PRIMARY KEY REFERENCES public.account(id),

  status              public.stream_entitlement_status NOT NULL DEFAULT 'none',

  -- Informational; relay gates on status, not source. NULL until granted.
  source              public.stream_entitlement_source,

  -- Links to the Subscription of §6 when source = own_subscription.
  subscription_id     uuid REFERENCES public.subscription(id),

  -- The school Click paying, when source = school_sponsored.
  sponsoring_click_id uuid REFERENCES public.click(id),

  -- The FIRST-AUTHORIZED-FETCH stamp (app-managed window, NOT StoreKit's intro
  -- trial). NULL until then; set once by the Slice-D fetch RPC under a row lock.
  trial_started_at    timestamptz,
  trial_expires_at    timestamptz,

  updated_at          timestamptz NOT NULL DEFAULT now()
);

-- ---- Deny-all posture (defense-in-depth) --------------------------------------
ALTER TABLE public.stream_entitlement ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.stream_entitlement FROM anon, authenticated;

COMMENT ON TABLE public.stream_entitlement IS
  'Slice C (post-v1.0 streaming). Source-agnostic, per-account (PK=account_id) receive gate the relay checks at download. status=none + trial_started_at NULL is the latent-trial (deliverable) state; the first authorized fetch flips it (Slice D). Deny-all (RLS, no policy, no client grant); real access via Slice-D SECURITY DEFINER RPCs. data-model §4.4 / PROTOCOL §11.4.';
COMMENT ON COLUMN public.stream_entitlement.trial_started_at IS
  'First-authorized-fetch stamp (app-managed 30-day window, distinct from StoreKit intro trial). NULL until the first delivery the relay authorizes; state-stamped so it never re-bootstraps. PROTOCOL §11.4.';
