-- public.republish_stream_blob
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0045_withdrawal_and_reblur_rpcs.sql, 0048_republish_deletes_predecessor_object.sql, 0093_outbox_wrap_crypto_shred.sql.
-- True-latest definition taken from 0093_outbox_wrap_crypto_shred.sql.

-- 0048_republish_deletes_predecessor_object.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625092001 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
--

-- 0048_republish_deletes_predecessor_object
-- FIX (slice 0): republish must FULLY crypto-shred its predecessor.
-- The Slice-E republish nulled the predecessor wrap + flipped state->superseded but did
-- NOT delete the ciphertext storage object, so the superseded predecessor's encrypted
-- bytes survived in the private stream-blobs bucket. PROTOCOL.md §11.2/§11.7 step 4 require
-- crypto-shred = discard the wrap AND delete the storage object — consistent with retract
-- (_shred_blob_object). We inline the same sanctioned storage.allow_delete_query LOCAL
-- bypass + object delete (rather than calling _shred_blob_object, which would set
-- state='shredded'; the supersede CAS must flip the predecessor to 'superseded' per §11.9).
-- Everything else (the §11.15 guardian-of-subject gate, the §11.12 current-gkv/current-epoch
-- successor seal, the single-CAS atomicity, the inherited expires_at, the monotone complete
-- subject set) is preserved byte-for-byte from the Slice-E definition.
CREATE OR REPLACE FUNCTION public.republish_stream_blob(
  p_old_blob_id uuid,
  p_storage_path text,
  p_wrapped_blob_key_b64 text,
  p_face_regions_ciphertext_b64 text,
  p_subject_person_ids uuid[],
  p_expected_version integer
) RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_account     uuid := auth.uid();
  v_click_id    uuid;
  v_gkv         uuid;
  v_state       public.stream_blob_state;
  v_version     int;
  v_uploaded_by uuid;
  v_expires_at  timestamptz;
  v_current_gkv uuid;
  v_epoch       int;
  v_new_blob    uuid;
  v_pid         uuid;
  v_locked_version int;
  v_locked_state   public.stream_blob_state;
  v_old_path    text;
begin
  if v_account is null then
    raise exception 'republish_stream_blob: no authenticated account';
  end if;

  -- Read the predecessor.
  select sb.click_id, sb.group_key_version_id, sb.state, sb.version,
         sb.uploaded_by, sb.expires_at, sb.storage_path
    into v_click_id, v_gkv, v_state, v_version, v_uploaded_by, v_expires_at, v_old_path
  from public.stream_blob sb where sb.id = p_old_blob_id;
  if v_click_id is null then
    raise exception 'republish_stream_blob: predecessor blob % not found', p_old_blob_id
      using errcode = 'no_data_found';
  end if;

  -- §11.15: current member of the blob's Click.
  if not public.is_member(p_click_id := v_click_id) then
    raise exception 'republish_stream_blob: not a member of the blob''s click'
      using errcode = '42501';
  end if;

  -- §11.15: guardian-of-a-subject (NOT uploaded_by) — a child's guardian can tighten
  -- ANY photographer's blob of their child within this Click.
  if not exists (
    select 1
    from public.stream_blob_subject sbs
    join public.guardianship g
      on g.person_id = sbs.person_id
     and g.account_id = v_account
    where sbs.blob_id = p_old_blob_id
  ) then
    raise exception 'republish_stream_blob: caller is not a guardian of any subject of blob %', p_old_blob_id
      using errcode = '42501';
  end if;

  -- The successor is sealed under the Click's CURRENT group key (so a rotation that
  -- raced the withdrawal forces a re-seal: see §11.12 case a). "Current" = highest version.
  select gkv.id into v_current_gkv
  from public.group_key_version gkv
  where gkv.click_id = v_click_id
  order by gkv.version desc limit 1;
  if v_current_gkv is null then
    raise exception 'republish_stream_blob: click % has no group key version', v_click_id;
  end if;

  -- Successor consent_epoch = the Click's CURRENT epoch, so the standing gate passes
  -- it (the withdrawn child is BLURRED, not clear, in this successor). Read, never advance.
  select coalesce(cde.epoch, 0) into v_epoch
  from public.click c
  left join public.click_distribution_epoch cde on cde.click_id = c.id
  where c.id = v_click_id;

  -- ===== THE COMPARE-AND-SET =====
  -- Lock the predecessor row and re-check (state=live ∧ version=expected) under the lock,
  -- so the mint + supersede are one atomic step with no serveable-predecessor window.
  select sb.state, sb.version into v_locked_state, v_locked_version
  from public.stream_blob sb
  where sb.id = p_old_blob_id
  for update;

  if v_locked_state <> 'live' or v_locked_version <> p_expected_version then
    -- CAS FAILURE. Do NOT mint a successor against a non-live / moved predecessor.
    -- The caller must re-read the current live successor and re-apply its re-blur on
    -- top (§11.12 case b). Signalled as serialization-failure for the retry loop.
    raise exception 'republish_stream_blob: CAS failed (predecessor state=% version=%, expected version=%); re-read the live successor and re-apply',
      v_locked_state, v_locked_version, p_expected_version
      using errcode = '40001';
  end if;

  -- Mint the successor: state=live, version 0, CURRENT consent_epoch + current gkv,
  -- INHERITING the predecessor's expires_at (never a fresh TTL — §11.12 case c).
  insert into public.stream_blob (
    click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
    storage_path, wrapped_blob_key, face_regions_ciphertext,
    consent_epoch, version, state, publish_batch_id
  ) values (
    v_click_id,
    v_current_gkv,
    v_uploaded_by,                -- preserve the ORIGINAL photographer's attribution
    now(),
    v_expires_at,                 -- INHERIT — no fresh TTL
    p_storage_path,
    decode(p_wrapped_blob_key_b64, 'base64'),
    decode(p_face_regions_ciphertext_b64, 'base64'),
    v_epoch,
    0,
    'live',
    null                          -- a successor is not part of a publish batch
  )
  returning id into v_new_blob;

  -- Preserve the COMPLETE subject set (prune nothing — the monotone region/subject rule).
  if p_subject_person_ids is not null then
    foreach v_pid in array p_subject_person_ids loop
      insert into public.stream_blob_subject (blob_id, person_id)
      values (v_new_blob, v_pid)
      on conflict (blob_id, person_id) do nothing;
    end loop;
  end if;

  -- Supersede the predecessor in the SAME CAS: null the wrap, flip state -> superseded,
  -- version++. (We hold its row lock; this is atomic with the mint.)
  update public.stream_blob
    set state = 'superseded',
        wrapped_blob_key = null,
        version = version + 1,
        shredded_at = now()
  where id = p_old_blob_id;

  -- AN17/SB2: the supersede nulls the predecessor's wrap on stream_blob; destroy the outbox's
  -- SECOND copy of that wrap in the SAME transaction too, or a poke claimed afterwards could
  -- still dispatch signed_url + the wrap from the stale outbox copy. Same shared helper the
  -- retract/admin-retract/TTL paths use, so every shred path is total.
  perform public._shred_outbox_wrap(p_old_blob_id);

  -- ***FIX (0048)***: physically DELETE the predecessor's ciphertext object so the
  -- crypto-shred is COMPLETE — discard the wrap AND delete the storage object, exactly
  -- as retract / _shred_blob_object do. Authorize the deliberate delete past the Supabase
  -- protect-delete trigger, transaction-scoped (LOCAL), then delete from the private bucket.
  -- A successor that reuses the same storage_path (it never does — a re-blur is a fresh
  -- object) would be guarded by the path inequality below.
  if v_old_path is not null and v_old_path <> p_storage_path then
    perform set_config('storage.allow_delete_query', 'true', true);
    delete from storage.objects
    where bucket_id = 'stream-blobs'
      and name = v_old_path;
  end if;

  return v_new_blob;
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.republish_stream_blob(uuid, text, text, text, uuid[], integer) from public;
grant execute on function public.republish_stream_blob(uuid, text, text, text, uuid[], integer) to authenticated;
revoke execute on function public.republish_stream_blob(uuid, text, text, text, uuid[], integer) from anon;
