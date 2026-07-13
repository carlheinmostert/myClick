-- Allow the PUBLISHER to fetch/decrypt their OWN blobs (for the outbound view's display + Download).
-- Your own publishes are always yours — bypass receive_scope/withdrawal (clauses 3+5) and entitlement
-- (clause 2 + latent-trial bootstrap) when uploaded_by = caller. Membership (clause 1) + liveness (clause 4)
-- still apply. The receive path (others' blobs) is byte-for-byte unchanged.
create or replace function public.fetch_stream_blob_ciphertext(p_blob_id uuid)
 returns table(blob_id uuid, click_id uuid, group_key_version_id uuid, storage_path text, wrapped_blob_key_b64 text, expires_at timestamp with time zone)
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
         encode(sb.wrapped_blob_key, 'base64'), sb.expires_at
  from public.stream_blob sb
  where sb.id = p_blob_id;
end;
$function$;