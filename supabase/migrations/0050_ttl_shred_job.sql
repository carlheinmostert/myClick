-- 0050_ttl_shred_job.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625092456 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
--

-- 0043_ttl_shred_job  (Slice I)
-- TTL crypto-shred at the retention window. PROTOCOL.md §11.5 / §11.9; data-model §7.10.
-- A relay-side scheduled job, NOT a client RPC. pg_cron is available on this preview project,
-- so we schedule with pg_cron (the §-task's first choice).

-- pg_cron lives in its own schema; installing it is idempotent.
CREATE EXTENSION IF NOT EXISTS pg_cron;

-- ---------------------------------------------------------------------------
-- The internal routine. SECURITY DEFINER, NO authenticated EXECUTE (it is relay machinery,
-- never a client surface). For every blob in state ('live','superseded') whose expires_at
-- has passed, crypto-shred via _shred_blob_object — which CASes state->shredded, version++,
-- nulls the wrap, and deletes the storage object. Already-shredded blobs are excluded by the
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
    -- delete object). It raises only if the blob vanished; guard so one gone row can't abort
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
REVOKE ALL ON FUNCTION public._ttl_shred_expired_blobs() FROM PUBLIC, anon, authenticated;
-- (postgres + service_role retain EXECUTE implicitly as owners/superusers; pg_cron runs as the
--  job owner. No authenticated grant — this is not a client surface.)

-- ---------------------------------------------------------------------------
-- Schedule it every 5 minutes via pg_cron. Idempotent: unschedule any prior copy of the same
-- job name first, then (re)schedule.
-- ---------------------------------------------------------------------------
DO $cron$
begin
  perform cron.unschedule(jobid)
  from cron.job
  where jobname = 'ttl_shred_expired_stream_blobs';

  perform cron.schedule(
    'ttl_shred_expired_stream_blobs',
    '*/5 * * * *',
    $job$select public._ttl_shred_expired_blobs();$job$
  );
end
$cron$;
