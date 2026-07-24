-- public._shred_blob_object
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 4 time(s) across 0046_retract_and_admin_shred.sql, 0075_shred_reroute_to_r2.sql, 0093_outbox_wrap_crypto_shred.sql.
-- True-latest definition taken from 0093_outbox_wrap_crypto_shred.sql.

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

  -- AN17/SB2: destroy the outbox's SECOND copy of the wrap (stream_notification_delivery) in
  -- the SAME transaction. Without this the crypto-shred is incomplete — a poke claimed after
  -- the shred could still dispatch signed_url + the wrap from the stale outbox copy. Same-txn
  -- so the wrap is gone everywhere atomically; the fail-closed guard in
  -- claim_stream_notification_deliveries turns a null outbox wrap into a non-dispatch.
  perform public._shred_outbox_wrap(p_blob_id);

  -- Byte half: the ciphertext now lives on Cloudflare R2, not Supabase Storage, so it cannot be deleted from
  -- Postgres. Enqueue the object key for the async R2-DELETE drain (the cron below -> stream-blob-shred edge
  -- fn). Belt-and-braces only: the wrap is already gone, so the queued bytes are undecryptable regardless.
  insert into public.stream_blob_r2_deletion (storage_path)
  values (v_storage_path)
  on conflict (storage_path) do nothing;
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._shred_blob_object(uuid) from public;
revoke all on function public._shred_blob_object(uuid) from anon;
revoke all on function public._shred_blob_object(uuid) from authenticated;
revoke all on function public._shred_blob_object(uuid) from public;
revoke all on function public._shred_blob_object(uuid) from anon;
revoke all on function public._shred_blob_object(uuid) from authenticated;
