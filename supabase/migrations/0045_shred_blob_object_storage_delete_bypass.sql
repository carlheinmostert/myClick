-- Streaming relay. Applied via Supabase MCP on the staging branch (2026-06-25); exported to the repo for the audit trail.
-- Original MCP name: 0039a_shred_blob_object_storage_delete_bypass. Reflects the schema live on the Supabase staging branch.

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
