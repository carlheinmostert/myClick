-- public.fetch_for_reblur
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0045_withdrawal_and_reblur_rpcs.sql.
-- True-latest definition taken from 0045_withdrawal_and_reblur_rpcs.sql.

-- ---------------------------------------------------------------------
-- fetch_for_reblur — the entitlement-EXEMPT, standing-withdrawal-EXEMPT re-blur fetch.
-- Returns the denied blob's ciphertext so a guardian's device can tighten it.
-- Gated on: current member ∧ guardian-of-a-StreamBlobSubject ∧ the blob's click.
-- Bypasses clause 2 (entitlement) and clause 5 (standing withdrawal). NEVER stamps
-- trial_started_at — a privacy operation must never start anyone's paid clock.
-- (Since ADR-0042 nothing on the receive path stamps it: fetch_stream_blob_ciphertext
-- used to, on first receive, and that lazy bootstrap is gone. This exemption is now
-- one nobody else needs — kept stated because the reason for it has not changed.)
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
  -- (clause 5 exempt), and NO trial_started_at stamp — which since ADR-0042 no path
  -- makes any more. That is the whole point of this path: retrieve the very blob the
  -- ordinary gate is refusing, to tighten it.
  return query
  select sb.id, sb.click_id, sb.group_key_version_id, sb.storage_path,
         encode(sb.wrapped_blob_key, 'base64'),
         encode(sb.face_regions_ciphertext, 'base64'),
         sb.consent_epoch, sb.version, sb.expires_at
  from public.stream_blob sb
  where sb.id = p_blob_id;
end;
$$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.fetch_for_reblur(uuid) from public;
grant execute on function public.fetch_for_reblur(uuid) to authenticated;
revoke execute on function public.fetch_for_reblur(uuid) from anon;
