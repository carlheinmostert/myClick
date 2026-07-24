-- 0075_shred_reroute_to_r2.sql
-- Phase 2 of the R2 blob-storage migration (ADR-0041 §2.4): re-route crypto-shred's BYTE half from a
-- Supabase Storage object DELETE to an R2 object DELETE, split into a synchronous crypto step and a queued
-- byte step.
--
-- ***HELD FROM STAGING UNTIL CUTOVER.*** This file is committed to git (the replay source) but is NOT
-- applied to the live staging DB by the overnight build, because on staging the blob bytes still live in
-- the Supabase `stream-blobs` bucket: applying the reroute there would stop deleting those bytes (the
-- enqueued R2 DELETE would target objects that don't exist on R2 yet) — a byte leak. It is applied together
-- with the v8 `stream-blob-url` deploy + the `stream-blob-shred` deploy + the `send-stream-notifications`
-- redeploy (the poke dispatcher now signs the R2 byte plane, not the retired Supabase `stream-blobs`
-- bucket — SB4; without it, post-cutover poke URLs 404 fleet-wide) + the `STREAM_SHRED_SECRET` at the
-- reviewed cutover (see the cutover runbook). Retract / admin-shred / republish-supersede / TTL-expiry all
-- already funnel through `_shred_blob_object`, so they inherit the reroute for free.

-- INTENTIONAL-REMOVAL: the Supabase Storage byte-delete (set_config storage.allow_delete_query + delete from
-- storage.objects where bucket_id='stream-blobs') is replaced by an enqueue into stream_blob_r2_deletion —
-- the byte plane moved from Supabase Storage to Cloudflare R2 per ADR-0041 §2.4. The synchronous crypto-shred
-- (wrap destruction + state='shredded' + version bump) is preserved verbatim; only the byte-delete transport
-- is rerouted.

-- ---------------------------------------------------------------------------------------------------------
-- 1. _shred_blob_object: discard the wrap SYNCHRONOUSLY (crypto-shred holds the instant the wrap is gone),
--    then enqueue the R2 object key for the async byte-delete drain. Replaces the storage.objects DELETE.
-- ---------------------------------------------------------------------------------------------------------
create or replace function public._shred_blob_object(p_blob_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_storage_path text;
begin
  select sb.storage_path into v_storage_path
  from public.stream_blob sb
  where sb.id = p_blob_id;

  if v_storage_path is null then
    raise exception '_shred_blob_object: blob % not found', p_blob_id
      using errcode = 'no_data_found';
  end if;

  -- Crypto-shred the key half: discard the wrap, mark shredded, bump version. SYNCHRONOUS — the ciphertext
  -- is unrecoverable the instant the wrap is gone (ADR-0041 §2.4). The crypto-shred guarantee holds HERE and
  -- never depends on the async drain below.
  update public.stream_blob
    set wrapped_blob_key = null,
        state            = 'shredded',
        shredded_at       = now(),
        version          = version + 1
  where id = p_blob_id;

  -- Byte half: the ciphertext now lives on Cloudflare R2, not Supabase Storage, so it cannot be deleted from
  -- Postgres. Enqueue the object key for the async R2-DELETE drain (the cron below -> stream-blob-shred edge
  -- fn). Belt-and-braces only: the wrap is already gone, so the queued bytes are undecryptable regardless.
  insert into public.stream_blob_r2_deletion (storage_path)
  values (v_storage_path)
  on conflict (storage_path) do nothing;
end;
$function$;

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
             url := 'https://gjwsgizrruxhviuffhqj.supabase.co/functions/v1/stream-blob-shred',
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

-- ---------------------------------------------------------------------------------------------------------
-- 3. Schedule the drain every minute (the notification-dispatch cadence). Idempotent by job name.
-- ---------------------------------------------------------------------------------------------------------
select cron.schedule(
  'drain-stream-blob-r2-deletions-every-minute',
  '* * * * *',
  $$select private.drain_stream_blob_r2_deletions_from_cron();$$
);
