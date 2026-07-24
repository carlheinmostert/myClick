-- public.retract_stream_blob
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0046_retract_and_admin_shred.sql.
-- True-latest definition taken from 0046_retract_and_admin_shred.sql.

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
  -- version++; object key enqueued for the async R2 byte-delete drain -- the wrap
  -- discard alone makes the ciphertext unrecoverable) under the held row lock.
  perform public._shred_blob_object(p_blob_id);
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.retract_stream_blob(uuid, int) from public;
revoke all on function public.retract_stream_blob(uuid, int) from anon;
grant execute on function public.retract_stream_blob(uuid, int) to authenticated;
