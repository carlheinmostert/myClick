-- 0046_retract_and_admin_shred.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625085707 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
-- Merged follow-on (staging version 20260625090206): shred_blob_object_storage_delete_bypass (immediate follow-on).
--

-- =====================================================================
-- 0039_retract_and_admin_shred
-- PROTOCOL.md §11.8 (retraction) + §11.10 (administrative shred) + §11.9 (CAS)
-- data-model §7.10 (retract_stream_blob / admin_retract_stream_blob rows)
--
-- Three objects:
--   _shred_blob_object(blob_id)        internal shared shred (no authenticated EXECUTE)
--   retract_stream_blob(id, ver)       uploaded_by-gated, CAS, the only publisher recall
--   admin_retract_stream_blob(id, ver) is_admin-gated, SHRED-ONLY (never supersede)
-- =====================================================================

-- ---------------------------------------------------------------------
-- _shred_blob_object: the shared crypto-shred effect.
-- Nulls the wrap, flips state -> shredded, stamps shredded_at, bumps version,
-- and DELETES the ciphertext object from the private stream-blobs bucket.
-- Caller is responsible for the CAS / authorization; this helper is the pure
-- shred mechanism and must NOT be reachable by authenticated/anon directly.
-- ---------------------------------------------------------------------
create or replace function public._shred_blob_object(p_blob_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_storage_path text;
begin
  -- Read the object path before we tear the row's secrets down.
  select sb.storage_path into v_storage_path
  from public.stream_blob sb
  where sb.id = p_blob_id;

  if v_storage_path is null then
    raise exception '_shred_blob_object: blob % not found', p_blob_id
      using errcode = 'no_data_found';
  end if;

  -- Crypto-shred: discard the wrapped per-blob key, mark shredded, bump version.
  -- (The caller has already flipped/checked state under its own CAS; this update
  -- is the destructive half and is idempotent on a re-entry — version still bumps.)
  update public.stream_blob
    set wrapped_blob_key = null,
        state            = 'shredded',
        shredded_at       = now(),
        version           = version + 1
  where id = p_blob_id;

  -- Delete the ciphertext object from the private bucket. The relay holds no key,
  -- so deleting the object is the irreversible half of the shred.
  delete from storage.objects
  where bucket_id = 'stream-blobs'
    and name = v_storage_path;
end;
$function$;

revoke all on function public._shred_blob_object(uuid) from public;
revoke all on function public._shred_blob_object(uuid) from anon;
revoke all on function public._shred_blob_object(uuid) from authenticated;

-- ---------------------------------------------------------------------
-- retract_stream_blob: the ONLY publisher-driven recall (§11.8).
-- uploaded_by-gated; CAS precondition state='live' AND version=expected.
-- On CAS mismatch raise 40001 (serialization) so the client re-reads + retries.
-- ---------------------------------------------------------------------
create or replace function public.retract_stream_blob(
  p_blob_id          uuid,
  p_expected_version int
)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_account        uuid := auth.uid();
  v_uploaded_by    uuid;
  v_locked_state   public.stream_blob_state;
  v_locked_version int;
begin
  if v_account is null then
    raise exception 'retract_stream_blob: no authenticated account';
  end if;

  -- Read for existence + publisher identity.
  select sb.uploaded_by into v_uploaded_by
  from public.stream_blob sb
  where sb.id = p_blob_id;
  if v_uploaded_by is null then
    raise exception 'retract_stream_blob: blob % not found', p_blob_id
      using errcode = 'no_data_found';
  end if;

  -- §11.8: uploaded_by-gated. Only the original publisher may retract.
  if v_uploaded_by <> v_account then
    raise exception 'retract_stream_blob: caller is not the publisher of blob %', p_blob_id
      using errcode = '42501';
  end if;

  -- ===== THE COMPARE-AND-SET (§11.9) =====
  -- Lock the row and re-check (state=live ∧ version=expected) under the lock.
  select sb.state, sb.version into v_locked_state, v_locked_version
  from public.stream_blob sb
  where sb.id = p_blob_id
  for update;

  if v_locked_state <> 'live' or v_locked_version <> p_expected_version then
    -- CAS FAILURE: the client must re-read fresh state and retry. Signalled as a
    -- serialization failure (no exception-driven control flow on the happy path).
    raise exception 'retract_stream_blob: CAS failed (state=% version=%, expected version=%); re-read and retry',
      v_locked_state, v_locked_version, p_expected_version
      using errcode = '40001';
  end if;

  -- CAS holds. Crypto-shred via the shared helper (state->shredded, wrap null,
  -- version++, object deleted) atomically under the held row lock.
  perform public._shred_blob_object(p_blob_id);
end;
$function$;

revoke all on function public.retract_stream_blob(uuid, int) from public;
revoke all on function public.retract_stream_blob(uuid, int) from anon;
grant execute on function public.retract_stream_blob(uuid, int) to authenticated;

-- ---------------------------------------------------------------------
-- admin_retract_stream_blob: SHRED-ONLY administrative moderation (§11.10).
-- is_admin(blob.click_id)-gated. Same shred effect; NEVER a supersede/re-publish.
-- Covers the orphaned-publisher case (uploaded_by has left the Click).
-- ---------------------------------------------------------------------
create or replace function public.admin_retract_stream_blob(
  p_blob_id          uuid,
  p_expected_version int
)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_account        uuid := auth.uid();
  v_click_id       uuid;
  v_locked_state   public.stream_blob_state;
  v_locked_version int;
begin
  if v_account is null then
    raise exception 'admin_retract_stream_blob: no authenticated account';
  end if;

  -- Read for existence + the Click whose admin authority governs this blob.
  select sb.click_id into v_click_id
  from public.stream_blob sb
  where sb.id = p_blob_id;
  if v_click_id is null then
    raise exception 'admin_retract_stream_blob: blob % not found', p_blob_id
      using errcode = 'no_data_found';
  end if;

  -- §11.10: is_admin-gated over the blob's Click. NOT uploaded_by, NOT guardian —
  -- this is the moderation authority that can remove an orphaned/abusive blob.
  if not public.is_admin(p_click_id := v_click_id) then
    raise exception 'admin_retract_stream_blob: caller is not an admin of click %', v_click_id
      using errcode = '42501';
  end if;

  -- ===== THE COMPARE-AND-SET (§11.9) =====
  select sb.state, sb.version into v_locked_state, v_locked_version
  from public.stream_blob sb
  where sb.id = p_blob_id
  for update;

  if v_locked_state <> 'live' or v_locked_version <> p_expected_version then
    raise exception 'admin_retract_stream_blob: CAS failed (state=% version=%, expected version=%); re-read and retry',
      v_locked_state, v_locked_version, p_expected_version
      using errcode = '40001';
  end if;

  -- SHRED-ONLY. There is no successor mint, no pixel rewrite, no re-publish path.
  -- An admin removes the blob; only a subject-guardian may ever author a pixel edit.
  perform public._shred_blob_object(p_blob_id);
end;
$function$;

revoke all on function public.admin_retract_stream_blob(uuid, int) from public;
revoke all on function public.admin_retract_stream_blob(uuid, int) from anon;
grant execute on function public.admin_retract_stream_blob(uuid, int) to authenticated;

-- ===========================================================================
-- Merged follow-on from staging version 20260625090206:
-- shred_blob_object_storage_delete_bypass (immediate follow-on)
-- ===========================================================================

-- Supabase guards storage.objects against direct DELETE via the protect_objects_delete
-- trigger (storage.protect_delete), which only permits a delete when the session-local
-- GUC storage.allow_delete_query = 'true'. Our server-side crypto-shred is a deliberate,
-- authorized object deletion (the caller RPC has already enforced gating + CAS), so we
-- set that GUC LOCAL (transaction-scoped, auto-reset) immediately before the delete.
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

  -- Crypto-shred the key half: discard the wrap, mark shredded, bump version.
  update public.stream_blob
    set wrapped_blob_key = null,
        state            = 'shredded',
        shredded_at       = now(),
        version           = version + 1
  where id = p_blob_id;

  -- Authorize the deliberate object deletion past the Supabase protect-delete trigger,
  -- transaction-scoped (LOCAL), then delete the ciphertext object from the private bucket.
  perform set_config('storage.allow_delete_query', 'true', true);
  delete from storage.objects
  where bucket_id = 'stream-blobs'
    and name = v_storage_path;
end;
$function$;

revoke all on function public._shred_blob_object(uuid) from public;
revoke all on function public._shred_blob_object(uuid) from anon;
revoke all on function public._shred_blob_object(uuid) from authenticated;
