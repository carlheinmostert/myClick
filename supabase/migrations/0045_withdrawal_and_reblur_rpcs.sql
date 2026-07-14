-- 0045_withdrawal_and_reblur_rpcs.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625084722 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
-- Merged follow-on (staging version 20260625084813): withdrawal_and_reblur_rpcs_revoke_anon (immediate follow-on ACL hardening).
--

-- =====================================================================
-- Slice E — Streaming relay: withdrawal STOP + restoration CORRECT RPCs
-- PROTOCOL.md §11.7 / §11.9 / §11.12 / §11.15 / §11.17 ; data-model §7.10
--
-- Four RPCs:
--   withdraw_distribution(person, click) -> int   STOP: advance epoch + upsert
--       the per-(person,click) distribution-revoked marker, MONOTONE.
--   set_distribution(person, click, bool)         consent write on optin.distribute;
--       re-enabling true is a PURE FORWARD write, never touches the marker.
--   fetch_for_reblur(blob) -> ciphertext row       entitlement-EXEMPT + standing-
--       withdrawal-EXEMPT; gated on member ∧ guardian-of-a-subject ∧ blob's click;
--       NEVER stamps trial_started_at.
--   republish_stream_blob(...) -> uuid             CORRECT: one CAS minting a
--       successor (state=live, CURRENT consent_epoch) AND nulling+superseding the
--       predecessor; successor preserves the COMPLETE subject/region set and
--       INHERITS the predecessor's expires_at. On CAS failure raises 40001 so the
--       caller re-reads the live successor and re-applies (§11.12 case b).
--
-- All SECURITY DEFINER, search_path pinned, EXECUTE granted to authenticated.
-- =====================================================================

-- ---------------------------------------------------------------------
-- withdraw_distribution — the STOP half (server-side, immediate, unconditional)
-- ---------------------------------------------------------------------
create or replace function public.withdraw_distribution(
  p_person_id uuid,
  p_click_id  uuid
) returns integer
  language plpgsql
  security definer
  set search_path to 'public', 'pg_temp'
as $$
declare
  v_account   uuid := auth.uid();
  v_new_epoch int;
begin
  if v_account is null then
    raise exception 'withdraw_distribution: no authenticated account';
  end if;

  -- is_guardian(person): only a guardian of the child may withdraw.
  if not public.is_guardian(p_person_id := p_person_id) then
    raise exception 'withdraw_distribution: caller is not a guardian of person %', p_person_id
      using errcode = '42501';
  end if;

  -- Advance the Click's monotone epoch counter and record it into the marker.
  -- The marker is MONOTONE: greatest(existing, new) guarantees a re-run or a race
  -- can never LOWER it. (_advance_click_epoch only ever increases, so greatest is
  -- belt-and-braces against any out-of-order upsert.)
  v_new_epoch := public._advance_click_epoch(p_click_id);

  insert into public.distribution_revocation (person_id, click_id, revoked_epoch)
    values (p_person_id, p_click_id, v_new_epoch)
  on conflict (person_id, click_id)
    do update set revoked_epoch = greatest(public.distribution_revocation.revoked_epoch,
                                           excluded.revoked_epoch);

  -- Pair the consent-state write: distribution is now OFF for this (person, click).
  -- The optin row must already exist (the child is opted into the Click). If no
  -- optin row exists, the withdrawal of the *marker* still stands (STOP is the
  -- load-bearing half); we update the flag where present.
  update public.optin
    set distribute = false
  where person_id = p_person_id and click_id = p_click_id;

  return v_new_epoch;
end;
$$;

-- ---------------------------------------------------------------------
-- set_distribution — the per-child, per-Click distribution-consent write.
-- Re-enabling (true) is a PURE FORWARD write: it does NOT touch the revoked marker.
-- Disabling (false) here writes the flag; the STOP marker flip is withdraw_distribution.
-- ---------------------------------------------------------------------
create or replace function public.set_distribution(
  p_person_id uuid,
  p_click_id  uuid,
  p_distribute boolean
) returns void
  language plpgsql
  security definer
  set search_path to 'public', 'pg_temp'
as $$
declare
  v_account uuid := auth.uid();
  v_rows    int;
begin
  if v_account is null then
    raise exception 'set_distribution: no authenticated account';
  end if;
  if p_distribute is null then
    raise exception 'set_distribution: distribute must be non-null (mandatory consent)'
      using errcode = '23502';
  end if;
  if not public.is_guardian(p_person_id := p_person_id) then
    raise exception 'set_distribution: caller is not a guardian of person %', p_person_id
      using errcode = '42501';
  end if;

  -- Write the consent flag on the existing opt-in. No schema default exists, so the
  -- mandatory-to-answer consent is structurally enforced at the optin row.
  update public.optin
    set distribute = p_distribute
  where person_id = p_person_id and click_id = p_click_id;
  get diagnostics v_rows = row_count;

  if v_rows = 0 then
    raise exception 'set_distribution: no opt-in for person % in click % to set distribution on',
      p_person_id, p_click_id
      using errcode = 'no_data_found';
  end if;

  -- Re-enabling true is FORWARD-ONLY: it deliberately does NOT lower or clear the
  -- distribution-revoked marker. Only future Publishes (sealed at a higher
  -- consent_epoch under the re-enabled consent) clear the standing gate; pre-
  -- withdrawal copies stay denied forever (PROTOCOL.md §11.7, ADR-0016 §2.6).
  -- => intentionally no touch of public.distribution_revocation here.
end;
$$;

-- ---------------------------------------------------------------------
-- fetch_for_reblur — the entitlement-EXEMPT, standing-withdrawal-EXEMPT re-blur fetch.
-- Returns the denied blob's ciphertext so a guardian's device can tighten it.
-- Gated on: current member ∧ guardian-of-a-StreamBlobSubject ∧ the blob's click.
-- Bypasses clause 2 (entitlement) and clause 5 (standing withdrawal). NEVER stamps
-- trial_started_at — a privacy operation must never start anyone's paid clock.
-- ---------------------------------------------------------------------
create or replace function public.fetch_for_reblur(p_blob_id uuid)
  returns table(
    blob_id              uuid,
    click_id             uuid,
    group_key_version_id uuid,
    storage_path         text,
    wrapped_blob_key_b64 text,
    face_regions_ciphertext_b64 text,
    consent_epoch        integer,
    version              integer,
    expires_at           timestamptz
  )
  language plpgsql
  security definer
  set search_path to 'public', 'pg_temp'
as $$
declare
  v_account  uuid := auth.uid();
  v_click_id uuid;
  v_state    public.stream_blob_state;
begin
  if v_account is null then
    raise exception 'fetch_for_reblur: no authenticated account';
  end if;

  select sb.click_id, sb.state into v_click_id, v_state
  from public.stream_blob sb where sb.id = p_blob_id;
  if v_click_id is null then
    raise exception 'fetch_for_reblur: blob % not found', p_blob_id
      using errcode = 'no_data_found';
  end if;

  -- §11.15 clause 1: current member of the blob's Click.
  if not public.is_member(p_click_id := v_click_id) then
    raise exception 'fetch_for_reblur: not a member of the blob''s click'
      using errcode = '42501';
  end if;

  -- §11.15 clause 2 (∧ clause 3 scope): the caller is a guardian of a person in
  -- this blob's subject set, in this blob's Click. Pure metadata join, no content.
  if not exists (
    select 1
    from public.stream_blob_subject sbs
    join public.guardianship g
      on g.person_id = sbs.person_id
     and g.account_id = v_account
    where sbs.blob_id = p_blob_id
  ) then
    raise exception 'fetch_for_reblur: caller is not a guardian of any subject of blob %', p_blob_id
      using errcode = '42501';
  end if;

  -- The blob must still be live to be worth re-blurring; a shredded blob is gone.
  -- (A superseded predecessor has no key; only the live successor is fetchable.)
  if v_state <> 'live' then
    raise exception 'fetch_for_reblur: blob is not live (state=%) — re-read the live successor', v_state
      using errcode = '42501';
  end if;

  -- NOTE: NO entitlement check (clause 2 exempt), NO standing-withdrawal check
  -- (clause 5 exempt), and NO trial_started_at stamp. That is the whole point of
  -- this path: retrieve the very blob the ordinary gate is refusing, to tighten it.
  return query
  select sb.id, sb.click_id, sb.group_key_version_id, sb.storage_path,
         encode(sb.wrapped_blob_key, 'base64'),
         encode(sb.face_regions_ciphertext, 'base64'),
         sb.consent_epoch, sb.version, sb.expires_at
  from public.stream_blob sb
  where sb.id = p_blob_id;
end;
$$;

-- ---------------------------------------------------------------------
-- republish_stream_blob — the CORRECT (restoration) half. ONE compare-and-set:
-- mint successor (state=live, stamped CURRENT consent_epoch so it passes the gate)
-- AND null+supersede the predecessor (version++ on both), then shred the predecessor.
-- Successor preserves the COMPLETE subject/region set and INHERITS the predecessor's
-- expires_at (never a fresh TTL). Guardian-of-a-subject gated (NOT uploaded_by).
-- On CAS failure raises 40001: the caller re-reads the live successor, re-blurs on
-- top, and retries (§11.12 case b — the loser re-derives from the winner).
-- ---------------------------------------------------------------------
create or replace function public.republish_stream_blob(
  p_old_blob_id                uuid,
  p_storage_path               text,
  p_wrapped_blob_key_b64       text,
  p_face_regions_ciphertext_b64 text,
  p_subject_person_ids         uuid[],
  p_expected_version           integer
) returns uuid
  language plpgsql
  security definer
  set search_path to 'public', 'pg_temp'
as $$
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
begin
  if v_account is null then
    raise exception 'republish_stream_blob: no authenticated account';
  end if;

  -- Read the predecessor.
  select sb.click_id, sb.group_key_version_id, sb.state, sb.version,
         sb.uploaded_by, sb.expires_at
    into v_click_id, v_gkv, v_state, v_version, v_uploaded_by, v_expires_at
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

  -- Supersede + crypto-shred the predecessor in the SAME CAS: null the wrap, flip
  -- state -> superseded, version++. (We hold its row lock; this is atomic with the mint.)
  update public.stream_blob
    set state = 'superseded',
        wrapped_blob_key = null,
        version = version + 1,
        shredded_at = now()
  where id = p_old_blob_id;

  return v_new_blob;
end;
$$;

-- ---------------------------------------------------------------------
-- Grants: all four are authenticated-callable (none are server-only here).
-- ---------------------------------------------------------------------
revoke all on function public.withdraw_distribution(uuid, uuid) from public;
revoke all on function public.set_distribution(uuid, uuid, boolean) from public;
revoke all on function public.fetch_for_reblur(uuid) from public;
revoke all on function public.republish_stream_blob(uuid, text, text, text, uuid[], integer) from public;

grant execute on function public.withdraw_distribution(uuid, uuid) to authenticated;
grant execute on function public.set_distribution(uuid, uuid, boolean) to authenticated;
grant execute on function public.fetch_for_reblur(uuid) to authenticated;
grant execute on function public.republish_stream_blob(uuid, text, text, text, uuid[], integer) to authenticated;;

-- ===========================================================================
-- Merged follow-on from staging version 20260625084813:
-- withdrawal_and_reblur_rpcs_revoke_anon (immediate follow-on ACL hardening)
-- ===========================================================================

-- Follow-up to 0038: explicitly revoke EXECUTE from anon on the four withdrawal/
-- re-blur RPCs (Supabase grants anon EXECUTE by default on new functions; the
-- privacy RPCs must be authenticated-only, matching the Slice D convention for
-- publish_stream_blob / fetch_stream_blob_ciphertext / list_stream). They fail
-- closed for anon regardless (auth.uid() is null -> raise), this is defence-in-depth.
revoke execute on function public.withdraw_distribution(uuid, uuid) from anon;
revoke execute on function public.set_distribution(uuid, uuid, boolean) from anon;
revoke execute on function public.fetch_for_reblur(uuid) from anon;
revoke execute on function public.republish_stream_blob(uuid, text, text, text, uuid[], integer) from anon;
