-- private.drain_stream_blob_r2_deletions_from_cron
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0075_shred_reroute_to_r2.sql, 0089_revoke_public_anon_execute.sql.
-- True-latest definition taken from 0075_shred_reroute_to_r2.sql.

-- ---------------------------------------------------------------------------------------------------------
-- 2. The drain: reconcile prior dispatches from net._http_response, then dispatch pending R2 deletes to the
--    stream-blob-shred edge function. Mirrors private.dispatch_stream_notifications_from_cron (Vault secret,
--    net.http_post, pg_cron). Runs in the `private` schema (not PostgREST-exposed).
-- ---------------------------------------------------------------------------------------------------------
create or replace function private.drain_stream_blob_r2_deletions_from_cron()
 returns integer
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_secret text;
  v_row    record;
  v_count  int := 0;
begin
  -- 2a. Reconcile: a prior dispatch whose async pg_net response returned 2xx marks its key deleted. R2
  --     DELETE is idempotent (404 on an absent object is also success), so a 404 counts too.
  update public.stream_blob_r2_deletion d
     set deleted_at = now()
    from net._http_response r
   where d.last_request_id = r.id
     and d.deleted_at is null
     and (r.status_code between 200 and 299 or r.status_code = 404);

  -- 2b. The shred dispatch secret (Vault). Fail loud if missing — never silently skip byte-deletion.
  select ds.decrypted_secret into v_secret
    from vault.decrypted_secrets ds
   where ds.name = 'STREAM_SHRED_SECRET'
   limit 1;
  if v_secret is null or length(btrim(v_secret)) = 0 then
    raise exception 'STREAM_SHRED_SECRET is missing from Vault';
  end if;

  -- 2c. Dispatch pending keys (undeleted, under the attempt cap), oldest first. Record the pg_net request id
  --     for the 2a reconcile on the next tick. Re-dispatching a not-yet-confirmed key is safe (idempotent).
  for v_row in
    select storage_path
      from public.stream_blob_r2_deletion
     where deleted_at is null
       and attempts < 10
     order by enqueued_at
     limit 50
  loop
    update public.stream_blob_r2_deletion
       set attempts = attempts + 1,
           last_request_id = net.http_post(
             -- Resolved at runtime from the database this is running in, never
             -- baked in. See private.edge_function_url: it raises rather than
             -- defaulting. A wrong project here would post shred requests at
             -- another project's bucket and mark our keys deleted on its 2xx.
             url := private.edge_function_url('stream-blob-shred'),
             body := jsonb_build_object('storage_path', v_row.storage_path),
             params := '{}'::jsonb,
             headers := jsonb_build_object(
               'Content-Type',    'application/json',
               'x-shred-secret',  v_secret
             ),
             timeout_milliseconds := 10000
           )
     where storage_path = v_row.storage_path;
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function private.drain_stream_blob_r2_deletions_from_cron() from public, anon;
