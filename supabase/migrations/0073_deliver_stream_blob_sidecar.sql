-- 0073 — X69 fix: deliver the group-key-sealed observation sidecar on the NORMAL delivery path.
--
-- The stream-envelope-v1 open path (StreamEnvelopeCrypto.openPublication) REQUIRES the observation
-- sidecar (face_regions_ciphertext) to open a still OR video publication. The delivery RPC never
-- returned it — only fetch_for_reblur did — a leftover from the pre-envelope BlobCrypto era where
-- normal delivery needed no sidecar. So the client's sidecar guard threw `malformedTransport` for
-- EVERY envelope blob (all new stills; new videos too, once publishable). The sidecar is already
-- STORED by publish_stream_blob; this only adds it to the delivered row. No new exposure: it is
-- group-key-sealed and goes to the same gated members who already receive the ciphertext.
--
-- Changing the RETURNS TABLE shape requires DROP + CREATE (Postgres cannot CREATE OR REPLACE a
-- function with a new return type). The body is reproduced VERBATIM from the live definition; the
-- only changes are the added `face_regions_ciphertext_b64` column (RETURNS TABLE + final SELECT).
-- Idempotent: drop-if-exists, re-grant, and re-revoke restore the exact prior ACL
-- (authenticated + service_role only; PUBLIC/anon revoked) on every replay.

-- INTENTIONAL-REMOVAL: v_latent — a dead boolean declared in the prior 0044 definition and referenced
-- nowhere in its body; dropped in this sidecar rewrite. The two other lines the function-redefinition gate
-- flags are EXTENDED, not removed: the SELECT ... INTO now also fetches sb.uploaded_by (own-blob bypass), and
-- the final projection inserts face_regions_ciphertext_b64 between the flagged tokens. No behaviour lost.

drop function if exists public.fetch_stream_blob_ciphertext(uuid);

create or replace function public.fetch_stream_blob_ciphertext(p_blob_id uuid)
  returns table(blob_id uuid, click_id uuid, group_key_version_id uuid, storage_path text,
                wrapped_blob_key_b64 text, face_regions_ciphertext_b64 text,
                expires_at timestamp with time zone)
  language plpgsql
  security definer
  set search_path to 'public', 'pg_temp'
as $function$
declare
  v_account     uuid := auth.uid();
  v_click_id    uuid;
  v_state       public.stream_blob_state;
  v_uploaded_by uuid;
  v_is_own      boolean;
  v_admits      boolean;
  v_has_row     boolean;
begin
  if v_account is null then
    raise exception 'fetch_stream_blob_ciphertext: no authenticated account';
  end if;

  select sb.click_id, sb.state, sb.uploaded_by into v_click_id, v_state, v_uploaded_by
  from public.stream_blob sb
  where sb.id = p_blob_id;
  if v_click_id is null then
    raise exception 'fetch_stream_blob_ciphertext: blob % not found', p_blob_id
      using errcode = 'no_data_found';
  end if;

  v_is_own := (v_uploaded_by = v_account);

  -- Clause 1: membership (always).
  if not public.is_member(p_click_id := v_click_id) then
    raise exception 'fetch_stream_blob_ciphertext: not a member of the blob''s click'
      using errcode = '42501';
  end if;

  -- Clause 4: liveness (always).
  if v_state <> 'live' then
    raise exception 'fetch_stream_blob_ciphertext: blob is not live (state=%)', v_state
      using errcode = '42501';
  end if;

  -- OWN BLOBS bypass the receive gates: your own publishes are always yours to fetch + decrypt.
  if not v_is_own then
    -- Clauses 3 + 5: receive_scope + standing withdrawal.
    if not public._stream_blob_deliverable_to(v_account, p_blob_id) then
      raise exception 'fetch_stream_blob_ciphertext: blob not deliverable to caller (scope/withdrawal)'
        using errcode = '42501';
    end if;

    -- Clause 2: entitlement (incl. latent-trial arm).
    v_admits := public._stream_entitlement_admits(v_account);
    if not v_admits then
      raise exception 'fetch_stream_blob_ciphertext: no active entitlement'
        using errcode = '42501';
    end if;

    -- LATENT-TRIAL BOOTSTRAP (receive path only — never for viewing your own).
    select exists(select 1 from public.stream_entitlement e where e.account_id = v_account)
      into v_has_row;
    if not v_has_row then
      insert into public.stream_entitlement (account_id, status, source, trial_started_at, trial_expires_at, updated_at)
      values (v_account, 'trial', 'trial', now(), now() + interval '30 days', now())
      on conflict (account_id) do nothing;
    else
      update public.stream_entitlement e
      set status = 'trial',
          source = coalesce(e.source, 'trial'),
          trial_started_at = now(),
          trial_expires_at = now() + interval '30 days',
          updated_at = now()
      where e.account_id = v_account
        and e.status = 'none'
        and e.trial_started_at is null;
    end if;
  end if;

  return query
  select sb.id, sb.click_id, sb.group_key_version_id, sb.storage_path,
         encode(sb.wrapped_blob_key, 'base64'),
         encode(sb.face_regions_ciphertext, 'base64'),
         sb.expires_at
  from public.stream_blob sb
  where sb.id = p_blob_id;
end;
$function$;

-- Restore the exact prior ACL: EXECUTE for authenticated + service_role; PUBLIC/anon revoked.
-- (DROP+CREATE re-introduces the default PUBLIC grant; strip it to avoid loosening the posture.)
grant execute on function public.fetch_stream_blob_ciphertext(uuid) to authenticated, service_role;
revoke execute on function public.fetch_stream_blob_ciphertext(uuid) from public;
revoke execute on function public.fetch_stream_blob_ciphertext(uuid) from anon;
