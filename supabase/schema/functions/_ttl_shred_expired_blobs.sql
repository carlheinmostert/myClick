-- public._ttl_shred_expired_blobs
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0050_ttl_shred_job.sql.
-- True-latest definition taken from 0050_ttl_shred_job.sql.

-- ---------------------------------------------------------------------------
-- The internal routine. SECURITY DEFINER, NO authenticated EXECUTE (it is relay machinery,
-- never a client surface). For every blob in state ('live','superseded') whose expires_at
-- has passed, crypto-shred via _shred_blob_object — which nulls the wrap, marks shredded,
-- bumps version, and enqueues the R2 object delete. The FOR UPDATE SKIP LOCKED select
-- serialises against a concurrent retract/republish; already-shredded blobs are excluded by the
-- state predicate, so a re-run is a no-op. The successor of a re-published blob INHERITS its
-- predecessor's expires_at (republish_stream_blob), so a successor fires on the predecessor's
-- ORIGINAL schedule — no life-laundering. We collect ids first, then shred, so the loop is not
-- disturbed by the state mutations it makes.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._ttl_shred_expired_blobs()
RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_id      uuid;
  v_shredded int := 0;
begin
  for v_id in
    select sb.id
    from public.stream_blob sb
    where sb.state in ('live','superseded')
      and now() >= sb.expires_at
    order by sb.id
    for update skip locked          -- don't fight a concurrent retract/republish on the same row
  loop
    -- _shred_blob_object is itself the CAS-safe shred (null wrap, state=shredded, version++,
    -- enqueue R2 object delete). It raises only if the blob vanished; guard so one gone row can't abort
    -- the whole sweep (idempotent, no exception-driven control flow).
    begin
      perform public._shred_blob_object(v_id);
      v_shredded := v_shredded + 1;
    exception when no_data_found then
      -- blob disappeared between select and shred (e.g. raced a retract) — skip.
      null;
    end;
  end loop;
  return v_shredded;
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
REVOKE ALL ON FUNCTION public._ttl_shred_expired_blobs() FROM PUBLIC, anon, authenticated;
