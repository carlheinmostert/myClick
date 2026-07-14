-- 0044_stream_publish_and_delivery_gate.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625080436 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
-- Merged follow-on (staging version 20260628073956): list_my_published_stream (a later streaming read RPC, folded here so it keeps a pure-integer version).
-- Note: this migration creates fetch_stream_blob_ciphertext. Its later allow-own patch
-- (staging 20260628075026) is intentionally NOT homed: workline X69's 0073 does a full
-- drop+create of fetch_stream_blob_ciphertext (reproduced verbatim from the live body,
-- incl. allow-own, plus the deliver-sidecar) and is the final definition on replay.
--

-- =====================================================================
-- Slice D — Streaming relay: publish + the FIVE-CLAUSE delivery gate +
-- the latent-trial bootstrap. PROTOCOL.md §11.2/§11.4/§11.9/§11.17,
-- data-model §7.10. Additive + idempotent. Builds on slices A/B/C
-- (0033–0036): optin.distribute, membership.receive_scope,
-- click_distribution_epoch + _advance_click_epoch, distribution_revocation,
-- stream_blob (+ _subject), stream_entitlement, the private stream-blobs bucket.
--
-- These three RPCs are client-facing (EXECUTE -> authenticated only), unlike
-- _advance_click_epoch which stays server-only. SECURITY DEFINER, search_path
-- pinned. bytea params arrive as base64 TEXT decoded in-SQL (put_content_key_wraps
-- pattern) — never a raw bytea param.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 0. Additive schema: publish idempotency key.
--    PROTOCOL.md §11.9 / data-model §7.10 require "at most one blob per
--    (publish_batch_id, click_id)". Slice A's stream_blob core did not carry
--    publish_batch_id; add it now (nullable for back-compat, partial-unique on
--    the pair). A multi-Click flick re-try re-drives the same batch with no dup.
-- -------------------------------------------------------------------
alter table public.stream_blob
  add column if not exists publish_batch_id uuid;

-- Partial unique index: one live-or-historical blob per (batch, click).
-- It includes shredded/superseded rows too — a retry must return the SAME
-- blob id even if that blob was later superseded, so the constraint spans all
-- states. NULL publish_batch_id rows (none exist yet) are excluded by the
-- partial predicate so the index never blocks a legacy/null insert.
create unique index if not exists stream_blob_batch_click_uniq
  on public.stream_blob (publish_batch_id, click_id)
  where publish_batch_id is not null;

-- --------------------------------------------------------------------
-- 1. publish_stream_blob  (PROTOCOL.md §11.2, §11.9 publish row, §11.14)
--    Gate: is_member ∧ can_capture. Reject under a non-current group key.
--    Idempotent on (publish_batch_id, click_id). consent_epoch stamped from
--    the SERVER's current Click epoch (never a client value). expires_at from
--    the Click's stream_ttl_days. Writes the COMPLETE subject set. state=live,
--    version=0.
-- ---------------------------------------------------------------------
create or replace function public.publish_stream_blob(
  p_click_id                    uuid,
  p_expected_group_key_version_id uuid,
  p_storage_path                text,
  p_wrapped_blob_key_b64        text,
  p_face_regions_ciphertext_b64 text,
  p_subject_person_ids          uuid[],
  p_publish_batch_id            uuid
) returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_account    uuid := auth.uid();
  v_can_capture boolean;
  v_current_gkv uuid;
  v_epoch      int;
  v_ttl_days   int;
  v_blob_id    uuid;
  v_pid        uuid;
begin
  if v_account is null then
    raise exception 'publish_stream_blob: no authenticated account';
  end if;

  -- Gate 1: membership + can_capture (read the flag directly; no helper exists).
  select m.can_capture into v_can_capture
  from public.membership m
  where m.click_id = p_click_id
    and m.account_id = v_account
    and m.state = 'active';

  if v_can_capture is null then
    raise exception 'publish_stream_blob: caller is not an active member of click %', p_click_id
      using errcode = '42501';
  end if;
  if not v_can_capture then
    raise exception 'publish_stream_blob: caller lacks can_capture in click %', p_click_id
      using errcode = '42501';
  end if;

  -- Idempotency: a retry of the same flick returns the EXISTING blob id.
  -- Checked before the group-key-currency gate so a retry succeeds even if the
  -- group key rotated after the original publish landed.
  if p_publish_batch_id is not null then
    select sb.id into v_blob_id
    from public.stream_blob sb
    where sb.publish_batch_id = p_publish_batch_id
      and sb.click_id = p_click_id;
    if v_blob_id is not null then
      return v_blob_id;
    end if;
  end if;

  -- Gate 2: reject a publish wrapped under a stale (non-current) group key.
  -- "Current" = the highest-version GroupKeyVersion for this Click.
  select gkv.id into v_current_gkv
  from public.group_key_version gkv
  where gkv.click_id = p_click_id
  order by gkv.version desc
  limit 1;

  if v_current_gkv is null then
    raise exception 'publish_stream_blob: click % has no group key version', p_click_id;
  end if;
  if p_expected_group_key_version_id is distinct from v_current_gkv then
    raise exception 'publish_stream_blob: expected group key version % is not current (%); re-sync and re-wrap',
      p_expected_group_key_version_id, v_current_gkv
      using errcode = '40001';  -- serialization-failure class: caller re-reads + retries
  end if;

  -- consent_epoch: stamp from the SERVER's current Click epoch. Read, do NOT
  -- advance (advancing is withdrawal's job, _advance_click_epoch). Absence = 0.
  select coalesce(cde.epoch, 0) into v_epoch
  from public.click c
  left join public.click_distribution_epoch cde on cde.click_id = c.id
  where c.id = p_click_id;

  -- expires_at from the Click's TTL.
  select c.stream_ttl_days into v_ttl_days
  from public.click c
  where c.id = p_click_id;

  insert into public.stream_blob (
    click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
    storage_path, wrapped_blob_key, face_regions_ciphertext,
    consent_epoch, version, state, publish_batch_id
  ) values (
    p_click_id,
    v_current_gkv,
    v_account,
    now(),
    now() + make_interval(days => coalesce(v_ttl_days, 30)),
    p_storage_path,
    decode(p_wrapped_blob_key_b64, 'base64'),
    decode(p_face_regions_ciphertext_b64, 'base64'),
    v_epoch,
    0,
    'live',
    p_publish_batch_id
  )
  returning id into v_blob_id;

  -- Write the COMPLETE subject set (sharing-on AND already-blurred subjects).
  if p_subject_person_ids is not null then
    foreach v_pid in array p_subject_person_ids loop
      insert into public.stream_blob_subject (blob_id, person_id)
      values (v_blob_id, v_pid)
      on conflict (blob_id, person_id) do nothing;
    end loop;
  end if;

  return v_blob_id;
end;
$$;

-- ---------------------------------------------------------------------
-- 2. _stream_entitlement_admits  (internal helper — clause 2 logic)
--    Returns true when the caller's entitlement admits delivery:
--      active own/family-shared subscription, an in-window trial, OR the
--      LATENT-TRIAL arm (status='none' & trial_started_at IS NULL, or no row).
--    Denies a lapsed account and an EXPIRED trial with no subscription.
--    Server-only (no EXECUTE grant) — used by the gate RPCs.
-- ---------------------------------------------------------------------
create or replace function public._stream_entitlement_admits(p_account_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select case
    when not exists (
      select 1 from public.stream_entitlement e where e.account_id = p_account_id
    )
      then true   -- no row yet = latent-trial arm
    else (
      select
        e.status = 'active'                                    -- own_subscription / family_shared
        or (e.status = 'trial'
              and e.trial_expires_at is not null
              and e.trial_expires_at > now())                  -- in-window trial
        or (e.status = 'none' and e.trial_started_at is null)  -- latent-trial arm
      from public.stream_entitlement e
      where e.account_id = p_account_id
    )
  end;
$$;

-- ----------------------------------------------------------------------
-- 3. _stream_blob_passes_scope_and_consent  (internal — clauses 3 & 5)
--    Evaluates, for a given blob and caller, clauses 3 (receive_scope) and
--    5 (standing withdrawal). Membership (clause 1) and liveness (clause 4)
--    are checked by callers directly. Returns true iff both pass.
--    Server-only.
-- ----------------------------------------------------------------------
create or replace function public._stream_blob_deliverable_to(
  p_account_id uuid,
  p_blob_id    uuid
) returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_click_id     uuid;
  v_consent_epoch int;
  v_scope        public.receive_scope;
  v_category     public.click_category;
begin
  select sb.click_id, sb.consent_epoch into v_click_id, v_consent_epoch
  from public.stream_blob sb
  where sb.id = p_blob_id;
  if v_click_id is null then
    return false;
  end if;

  -- Clause 5 (standing withdrawal): deny if ANY subject of the blob carries a
  -- revoked_epoch > the blob's consent_epoch. Absence of a revocation row = 0,
  -- which is never > consent_epoch, so an un-withdrawn subject never trips it.
  if exists (
    select 1
    from public.stream_blob_subject sbs
    join public.distribution_revocation dr
      on dr.person_id = sbs.person_id
     and dr.click_id  = v_click_id
    where sbs.blob_id = p_blob_id
      and dr.revoked_epoch > v_consent_epoch
  ) then
    return false;
  end if;

  -- Clause 3 (receive_scope): the caller's per-Click scope.
  select m.receive_scope into v_scope
  from public.membership m
  where m.click_id = v_click_id
    and m.account_id = p_account_id
    and m.state = 'active';
  if v_scope is null then
    return false;  -- not an active member (clause 1 belt-and-braces)
  end if;

  if v_scope = 'off' then
    return false;  -- 'off' never delivers
  elsif v_scope = 'mine' then
    -- 'mine' requires the blob's subject set to intersect the caller's guarded
    -- persons (the dependents they guard).
    return exists (
      select 1
      from public.stream_blob_subject sbs
      join public.guardianship g
        on g.person_id = sbs.person_id
       and g.account_id = p_account_id
      where sbs.blob_id = p_blob_id
    );
  else -- v_scope = 'all'
    -- 'all' subject to the Click-shape gate: in an asymmetric (school) Click,
    -- 'all' is staff/admin only; an ordinary member is held to just-mine.
    select c.category into v_category from public.click c where c.id = v_click_id;
    if v_category = 'school' and not public.is_admin(p_click_id := v_click_id) then
      -- ordinary school member with scope 'all' -> behaves as 'mine'
      return exists (
        select 1
        from public.stream_blob_subject sbs
        join public.guardianship g
          on g.person_id = sbs.person_id
         and g.account_id = p_account_id
        where sbs.blob_id = p_blob_id
      );
    end if;
    return true;  -- symmetric Click, or school staff/admin: full 'all'
  end if;
end;
$$;

-- ----------------------------------------------------------------------
-- 4. fetch_stream_blob_ciphertext  (PROTOCOL.md §11.4 — THE FIVE-CLAUSE GATE)
--    + the latent-trial bootstrap (§11.17). All five clauses must hold:
--      (1) membership; (2) entitlement (incl. latent-trial arm);
--      (3) receive_scope; (4) state='live'; (5) standing withdrawal.
--    On admission through the latent-trial arm, stamp the trial under a row
--    lock, idempotently. Returns the authorized storage_path (+ metadata the
--    device needs to unwrap). The signed-URL minting is a thin service-role
--    edge-function step (see migration note + scaffold); this RPC IS the gate.
-- ---------------------------------------------------------------------
create or replace function public.fetch_stream_blob_ciphertext(p_blob_id uuid)
returns table (
  blob_id              uuid,
  click_id             uuid,
  group_key_version_id uuid,
  storage_path         text,
  wrapped_blob_key_b64 text,
  expires_at           timestamptz
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_account   uuid := auth.uid();
  v_click_id  uuid;
  v_state     public.stream_blob_state;
  v_admits    boolean;
  v_has_row   boolean;
  v_latent    boolean;
begin
  if v_account is null then
    raise exception 'fetch_stream_blob_ciphertext: no authenticated account';
  end if;

  select sb.click_id, sb.state into v_click_id, v_state
  from public.stream_blob sb
  where sb.id = p_blob_id;
  if v_click_id is null then
    raise exception 'fetch_stream_blob_ciphertext: blob % not found', p_blob_id
      using errcode = 'no_data_found';
  end if;

  -- Clause 1: membership.
  if not public.is_member(p_click_id := v_click_id) then
    raise exception 'fetch_stream_blob_ciphertext: not a member of the blob''s click'
      using errcode = '42501';
  end if;

  -- Clause 4: liveness — state = live (NOT merely shredded_at IS NULL; this is
  -- what closes the supersede window).
  if v_state <> 'live' then
    raise exception 'fetch_stream_blob_ciphertext: blob is not live (state=%)', v_state
      using errcode = '42501';
  end if;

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

  -- LATENT-TRIAL BOOTSTRAP: if admitted via the none/no-row arm, stamp the
  -- trial under a row lock, idempotently. A non-null trial_started_at never
  -- re-bootstraps. fetch_for_reblur (a future RPC) is the explicit exception
  -- that must NOT bootstrap; this ordinary delivery path does.
  select exists(select 1 from public.stream_entitlement e where e.account_id = v_account)
    into v_has_row;

  if not v_has_row then
    -- No row: insert the trial. ON CONFLICT makes a concurrent first-fetch safe
    -- (the loser no-ops, never re-stamping).
    insert into public.stream_entitlement (account_id, status, source, trial_started_at, trial_expires_at, updated_at)
    values (v_account, 'trial', 'trial', now(), now() + interval '30 days', now())
    on conflict (account_id) do nothing;
  else
    -- Row exists. Lock it, and stamp only if it is the latent arm
    -- (status='none' AND trial_started_at IS NULL). Idempotent: a row already
    -- past bootstrap (trial_started_at not null, or status<>none) is untouched.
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

  -- All five clauses passed. Return the authorization + the storage_path and
  -- the per-blob wrap the device needs to decrypt. The actual signed URL is
  -- minted by a thin service-role step (edge function) that calls this RPC for
  -- authz, then creates the signed URL against the private stream-blobs bucket.
  -- We do NOT fake a URL and do NOT widen bucket access.
  return query
  select sb.id, sb.click_id, sb.group_key_version_id, sb.storage_path,
         encode(sb.wrapped_blob_key, 'base64'), sb.expires_at
  from public.stream_blob sb
  where sb.id = p_blob_id;
end;
$$;

-- ---------------------------------------------------------------------
-- 5. list_stream  (PROTOCOL.md §11.4 count rule, data-model §7.10)
--    is_member-gated. For an ENTITLED caller: returns deliverable blob
--    references gated by ALL FIVE clauses. For a NON-entitled (lapsed) member:
--    returns only a COUNT of waiting photos computed AFTER receive_scope +
--    state=live + standing-withdrawal (the honest per-caller deliverable count,
--    never the gross total). receive_scope='off' => 0. Never a teaser.
--    Returns a single row: (entitled, deliverable_count, blobs jsonb).
-- ----------------------------------------------------------------------
create or replace function public.list_stream(p_click_id uuid)
returns table (
  entitled          boolean,
  deliverable_count integer,
  blobs             jsonb
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_account  uuid := auth.uid();
  v_entitled boolean;
  v_count    integer;
  v_blobs    jsonb;
begin
  if v_account is null then
    raise exception 'list_stream: no authenticated account';
  end if;

  -- is_member-gated.
  if not public.is_member(p_click_id := p_click_id) then
    raise exception 'list_stream: not a member of click %', p_click_id
      using errcode = '42501';
  end if;

  v_entitled := public._stream_entitlement_admits(v_account);

  -- The per-caller deliverable set: live blobs in this Click that pass
  -- receive_scope (clause 3) + standing-withdrawal (clause 5). Computed the same
  -- way whether entitled or not — the count an unentitled member sees is the
  -- HONEST count of what WOULD reach them, never the gross total.
  select count(*)::int into v_count
  from public.stream_blob sb
  where sb.click_id = p_click_id
    and sb.state = 'live'
    and public._stream_blob_deliverable_to(v_account, sb.id);

  if v_entitled then
    select coalesce(jsonb_agg(
             jsonb_build_object(
               'blob_id', sb.id,
               'group_key_version_id', sb.group_key_version_id,
               'uploaded_by', sb.uploaded_by,
               'uploaded_at', sb.uploaded_at,
               'expires_at', sb.expires_at,
               'version', sb.version
             ) order by sb.uploaded_at desc
           ), '[]'::jsonb)
      into v_blobs
    from public.stream_blob sb
    where sb.click_id = p_click_id
      and sb.state = 'live'
      and public._stream_blob_deliverable_to(v_account, sb.id);
  else
    -- Non-entitled: COUNT only, never references (no teaser).
    v_blobs := null;
  end if;

  return query select v_entitled, v_count, v_blobs;
end;
$$;

-- ----------------------------------------------------------------------
-- 6. EXECUTE grants. These three are CLIENT-FACING -> authenticated only.
--    The internal helpers (_stream_entitlement_admits, _stream_blob_deliverable_to)
--    get NO grant (server-only, like _advance_click_epoch). Revoke from
--    public/anon defensively.
-- --------------------------------------------------------------------
revoke all on function public.publish_stream_blob(uuid,uuid,text,text,text,uuid[],uuid) from public, anon;
revoke all on function public.fetch_stream_blob_ciphertext(uuid) from public, anon;
revoke all on function public.list_stream(uuid) from public, anon;
revoke all on function public._stream_entitlement_admits(uuid) from public, anon, authenticated;
revoke all on function public._stream_blob_deliverable_to(uuid,uuid) from public, anon, authenticated;

grant execute on function public.publish_stream_blob(uuid,uuid,text,text,text,uuid[],uuid) to authenticated;
grant execute on function public.fetch_stream_blob_ciphertext(uuid) to authenticated;
grant execute on function public.list_stream(uuid) to authenticated;
;

-- ===========================================================================
-- Merged follow-on from staging version 20260628073956:
-- list_my_published_stream (a later streaming read RPC, folded here so it keeps a pure-integer version)
-- ===========================================================================

-- The OUTBOUND server path: the caller's OWN published live blobs for a Click, ungated by receive_scope
-- (your own publishes are always visible to you). is_member-gated. Mirrors list_stream's blob shape so the
-- client decodes it identically. list_stream stays receive-only; this is the missing outbound half.
create or replace function public.list_my_published_stream(p_click_id uuid)
returns table(blobs jsonb)
language plpgsql
stable security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_account uuid := auth.uid();
  v_blobs   jsonb;
begin
  if v_account is null then
    raise exception 'list_my_published_stream: no authenticated account';
  end if;

  if not public.is_member(p_click_id := p_click_id) then
    raise exception 'list_my_published_stream: not a member of click %', p_click_id
      using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(
           jsonb_build_object(
             'blob_id', sb.id,
             'group_key_version_id', sb.group_key_version_id,
             'uploaded_by', sb.uploaded_by,
             'uploaded_at', sb.uploaded_at,
             'expires_at', sb.expires_at,
             'version', sb.version
           ) order by sb.uploaded_at desc
         ), '[]'::jsonb)
    into v_blobs
  from public.stream_blob sb
  where sb.click_id = p_click_id
    and sb.state = 'live'
    and sb.uploaded_by = v_account;

  return query select v_blobs;
end;
$function$;

revoke all on function public.list_my_published_stream(uuid) from anon;
grant execute on function public.list_my_published_stream(uuid) to authenticated;
