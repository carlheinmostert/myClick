-- 0093_outbox_wrap_crypto_shred.sql
--
-- AN17/SB2: make Stream crypto-shred TOTAL across the notification outbox.
--
-- THE BUG
--   stream_notification_delivery (the APNs outbox for Stream pokes) keeps a SECOND copy of the
--   per-blob wrapped key (wrapped_blob_key_b64) plus its storage_path per enqueued poke
--   (migration 0065). The crypto-shred that nulls stream_blob.wrapped_blob_key NEVER touched
--   these outbox copies — no shred step, no cleanup job, no cascade (the FK on delete cascade
--   only fires on a row DELETE; shred is an UPDATE that nulls). So:
--     - Migrations 0074/0075's promise "unrecoverable the instant the wrap is gone" was FALSE:
--       stream_blob.wrapped_blob_key was NOT the sole persistence of the wrap.
--     - A poke CLAIMED AFTER the shred still dispatched signed_url + the wrap to devices — the
--       blob was re-deliverable from the outbox copy even after the user believed it destroyed.
--
-- THE FIX (Carl's rule: shred must be total)
--   1. Every path that nulls stream_blob.wrapped_blob_key now nulls the outbox copy in the SAME
--      transaction, via the new shared helper public._shred_outbox_wrap(blob_id). It nulls
--      wrapped_blob_key_b64 AND storage_path on EVERY outbox row for the blob (pending + sent
--      history), because storage_path alone lets a holder mint a fresh signed_url to the
--      ciphertext. Callers: _shred_blob_object (retract / admin-retract / TTL-expiry) and
--      republish_stream_blob (supersede).
--   2. claim_stream_notification_deliveries gains a FAIL-CLOSED guard: a delivery whose blob's
--      wrapped_blob_key is null is NOT claimed — left unclaimed, never dispatched. The blob-side
--      wrap is the single source of truth for "is this blob still openable"; the outbox copy is
--      treated as untrusted after shred.
--   3. A one-shot backfill (section 5) nulls the wrap + storage_path on outbox rows whose blob
--      is ALREADY shredded/superseded, closing the historical leak.
--
-- WHY THE FULL BODIES ARE RESTATED HERE (ADR-0050 / precedent 0090)
--   Function bodies canonically live in supabase/schema/functions/<name>.sql, edited in place
--   so git diffs them. This migration restates the three changed bodies VERBATIM from those
--   canonical files so that (a) the migration ledger records the change, and (b)
--   `sql_functions.py extract` resolves the corrected body from here as true-latest and stays
--      in sync with the canonical files. The canonical files are re-applied on every deploy
--      (CI + seed, after migrations); the two are kept byte-identical. This mirrors how 0090
--      restated the live-activity burst-hygiene bodies.
--
-- ROW DELETION (intentionally NOT done)
--   Sent-history outbox rows are NOT deleted. The outbox table has no retention/TTL column of
--   its own (only the blob's expires_at, which the outbox row does not carry), so an age-gated
--   purge would be a guess. Fail-closed per the brief: shredding the wrap (nulling) is safe;
--   deleting rows is not without a retention policy. Nulling the secret material is sufficient
--   to close the re-delivery hole. A retention policy for stale sent/failed outbox rows is
--   flagged as a separate follow-up.

-- ===========================================================================
-- 0. Make the outbox wrap copies NULLABLE. THIS IS THE ENABLING FIX.
--    stream_notification_delivery.storage_path and .wrapped_blob_key_b64 were declared
--    NOT NULL in migration 0065 (lines 18-19). But the whole point of AN17/SB2 is to NULL
--    both columns on crypto-shred — _shred_outbox_wrap, and the section-5 backfill below,
--    set them to null. Against the NOT NULL constraints every shred path (retract /
--    admin-retract / TTL-expiry / republish) and the one-shot backfill would RAISE 23502
--    instead of shredding — a security-critical regression that leaves the wrap recoverable.
--    Dropping NOT NULL is what lets a crypto-shred actually null them. Naturally idempotent:
--    DROP NOT NULL on an already-nullable column is a no-op, so re-running is safe.
-- ===========================================================================
alter table public.stream_notification_delivery alter column storage_path        drop not null;
alter table public.stream_notification_delivery alter column wrapped_blob_key_b64 drop not null;

-- ===========================================================================
-- 1. public._shred_outbox_wrap — NEW shared helper. Single owner of the outbox
--    half of every crypto-shred. Canonical: supabase/schema/functions/_shred_outbox_wrap.sql.
-- ===========================================================================
create or replace function public._shred_outbox_wrap(p_blob_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
begin
  -- Null BOTH the wrap copy and its storage path on every outbox row for this blob, regardless
  -- of state. The 'sent'/'failed' history rows are retained (no row deletion without a
  -- retention policy — fail-closed per AN17/SB2 brief); only the secret material is destroyed.
  update public.stream_notification_delivery
     set wrapped_blob_key_b64 = null,
         storage_path         = null,
         updated_at           = now()
   where blob_id = p_blob_id
     and (wrapped_blob_key_b64 is not null or storage_path is not null);
end;
$function$;

revoke all on function public._shred_outbox_wrap(uuid) from public;
revoke all on function public._shred_outbox_wrap(uuid) from anon;
revoke all on function public._shred_outbox_wrap(uuid) from authenticated;

-- ===========================================================================
-- 2. public._shred_blob_object — restated with the outbox-shred call added right
--    after the blob-side UPDATE. Used by retract_stream_blob, admin_retract_stream_blob,
--    and _ttl_shred_expired_blobs, so all three inherit the fix. The body below is the
--    0075 (R2-reroute) shape + the AN17/SB2 outbox call; on a from-zero replay 0075 defines
--    this function first and this restatement amends it. Canonical:
--    supabase/schema/functions/_shred_blob_object.sql.
-- ===========================================================================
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

revoke all on function public._shred_blob_object(uuid) from public;
revoke all on function public._shred_blob_object(uuid) from anon;
revoke all on function public._shred_blob_object(uuid) from authenticated;

-- ===========================================================================
-- 3. public.republish_stream_blob — restated with the outbox-shred call added right
--    after the predecessor supersede UPDATE. Canonical:
--    supabase/schema/functions/republish_stream_blob.sql. Body is the 0048 shape + the
--    AN17/SB2 outbox call.
-- ===========================================================================
create or replace function public.republish_stream_blob(
  p_old_blob_id uuid,
  p_storage_path text,
  p_wrapped_blob_key_b64 text,
  p_face_regions_ciphertext_b64 text,
  p_subject_person_ids uuid[],
  p_expected_version integer
) returns uuid
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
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

  -- ***FIX (0041)***: physically DELETE the predecessor's ciphertext object so the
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

revoke all on function public.republish_stream_blob(uuid, text, text, text, uuid[], integer) from public;
grant execute on function public.republish_stream_blob(uuid, text, text, text, uuid[], integer) to authenticated;
revoke execute on function public.republish_stream_blob(uuid, text, text, text, uuid[], integer) from anon;

-- ===========================================================================
-- 4. public.claim_stream_notification_deliveries — restated with the FAIL-CLOSED
--    guard: a delivery whose blob's wrapped_blob_key is null is NOT claimed. Canonical:
--    supabase/schema/functions/claim_stream_notification_deliveries.sql.
-- ===========================================================================
create or replace function public.claim_stream_notification_deliveries(p_limit integer default 50)
returns table (
    delivery_id            uuid,
    target_account_id      uuid,
    token_hex              text,
    environment            text,
    bundle_id              text,
    blob_id                uuid,
    click_id               uuid,
    group_key_version_id   uuid,
    storage_path           text,
    wrapped_blob_key_b64   text,
    recent_count           integer
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    return query
    with claimed as (
        select d.id
          from public.stream_notification_delivery d
          join public.stream_blob sb on sb.id = d.blob_id
         where (
                (d.state = 'pending' and d.available_at <= now())
                or (d.state = 'sending' and d.locked_at < now() - interval '15 minutes')
           )
           -- AN17/SB2 FAIL-CLOSED GUARD: never claim a delivery whose blob's wrap is gone.
           -- The outbox keeps its own copy of wrapped_blob_key_b64, but that copy is STALE once
           -- the blob is shredded/superseded — _shred_outbox_wrap nulls it in the same txn, yet
           -- a claim that raced just ahead of the shred, or a row whose outbox copy was missed,
           -- must not dispatch signed_url + a dead wrap. The wrap on stream_blob is the SINGLE
           -- source of truth for "is this blob still openable". If it is null, leave the outbox
           -- row unclaimed (it is not destroyed — a retention pass owns row deletion) rather
           -- than re-deliver a destroyed blob. Fail-closed: no wrap, no dispatch.
           and sb.wrapped_blob_key is not null
         order by d.created_at
         limit greatest(1, least(coalesce(p_limit, 50), 100))
         for update skip locked
    ),
    updated as (
        update public.stream_notification_delivery d
           set state = 'sending',
               locked_at = now(),
               attempt_count = d.attempt_count + 1,
               updated_at = now()
          from claimed
         where d.id = claimed.id
         returning d.id,
                   d.target_account_id,
                   d.push_token_id,
                   d.blob_id,
                   d.click_id,
                   d.group_key_version_id,
                   d.storage_path,
                   d.wrapped_blob_key_b64,
                   d.recent_count
    )
    select u.id,
           u.target_account_id,
           pt.token_hex,
           pt.environment,
           pt.bundle_id,
           u.blob_id,
           u.click_id,
           u.group_key_version_id,
           u.storage_path,
           u.wrapped_blob_key_b64,
           u.recent_count
      from updated u
      join public.push_token pt on pt.id = u.push_token_id
     order by u.id;
end;
$$;

comment on function public.claim_stream_notification_deliveries(integer) is
    'Service-role RPC for send-stream-notifications. Claims pending Stream poke deliveries and returns routing plus opaque blob metadata. signed_url is minted by the edge function at dispatch. AN17/SB2: fail-closed — a delivery whose blob''s wrapped_blob_key is null is never claimed (the blob is shredded/superseded; the outbox copy is untrusted).';

revoke execute on function public.claim_stream_notification_deliveries(integer) from public, anon, authenticated;
grant execute on function public.claim_stream_notification_deliveries(integer) to service_role;

-- ===========================================================================
-- 5. HISTORICAL BACKFILL (one-shot). Null the stale wrap + storage_path on every outbox
--    row whose blob is ALREADY destroyed (wrapped_blob_key is null on stream_blob — set by a
--    prior retract / admin-retract / TTL-expiry / supersede). These rows escaped the
--    going-forward fix because they were shredded before _shred_outbox_wrap existed.
--
--    Provably safe: the predicate joins to stream_blob and requires wrapped_blob_key IS NULL,
--    so ONLY rows whose blob is already unreadable are touched. No live blob is affected; no
--    row is deleted. Idempotent — a second run is a no-op (NULL stays NULL).
-- ===========================================================================
with shredded as (
    select d.id
      from public.stream_notification_delivery d
      join public.stream_blob sb on sb.id = d.blob_id
     where sb.wrapped_blob_key is null
       and (d.wrapped_blob_key_b64 is not null or d.storage_path is not null)
)
update public.stream_notification_delivery d
   set wrapped_blob_key_b64 = null,
       storage_path         = null,
       updated_at           = now()
  from shredded
 where d.id = shredded.id;
