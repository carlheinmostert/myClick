-- public.admin_retract_stream_blob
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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.admin_retract_stream_blob(uuid, int) from public;
revoke all on function public.admin_retract_stream_blob(uuid, int) from anon;
grant execute on function public.admin_retract_stream_blob(uuid, int) to authenticated;
