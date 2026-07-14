-- 0043_stream_blobs_storage_bucket.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625075806 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
--

-- =============================================================================
-- 0036_stream_blobs_storage_bucket  (Slice C — private ciphertext object store)
-- data-model.md §4.4 / PROTOCOL.md §11.3
-- The relay holds no decrypt key; objects are ciphertext. The only path to a
-- byte is a signed URL minted inside the (future, Slice D) SECURITY DEFINER
-- fetch RPCs; uploads are pre-signed inside publish. NO direct client read/write.
-- Additive + idempotent.
-- =============================================================================

-- ---- The PRIVATE bucket -------------------------------------------------------
-- public = false => no anonymous CDN download; every object access needs a
-- service-role-minted signed URL.
INSERT INTO storage.buckets (id, name, public)
VALUES ('stream-blobs', 'stream-blobs', false)
ON CONFLICT (id) DO UPDATE SET public = EXCLUDED.public;

-- ---- Explicit deny-all on storage.objects for this bucket ----------------------
-- storage.objects already has RLS enabled with zero policies, so anon/authenticated
-- are denied by default. We add EXPLICIT, NAMED, bucket-scoped deny policies as a
-- legible, defense-in-depth marker: even if some other bucket later adds permissive
-- object policies to the shared storage.objects table, none can widen access to a
-- stream-blobs object. The policies match no rows for client roles (USING false),
-- so SELECT/INSERT/UPDATE/DELETE on a stream-blobs object are all denied to
-- anon + authenticated. The service role (used inside SECURITY DEFINER RPCs and
-- by signed-URL minting) bypasses RLS and is unaffected.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname='storage' AND tablename='objects'
      AND policyname='stream_blobs_deny_select'
  ) THEN
    CREATE POLICY stream_blobs_deny_select ON storage.objects
      FOR SELECT TO anon, authenticated
      USING (false);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname='storage' AND tablename='objects'
      AND policyname='stream_blobs_deny_insert'
  ) THEN
    CREATE POLICY stream_blobs_deny_insert ON storage.objects
      FOR INSERT TO anon, authenticated
      WITH CHECK (false);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname='storage' AND tablename='objects'
      AND policyname='stream_blobs_deny_update'
  ) THEN
    CREATE POLICY stream_blobs_deny_update ON storage.objects
      FOR UPDATE TO anon, authenticated
      USING (false) WITH CHECK (false);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname='storage' AND tablename='objects'
      AND policyname='stream_blobs_deny_delete'
  ) THEN
    CREATE POLICY stream_blobs_deny_delete ON storage.objects
      FOR DELETE TO anon, authenticated
      USING (false);
  END IF;
END $$;
