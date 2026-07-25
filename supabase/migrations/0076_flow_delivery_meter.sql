-- 0076_flow_delivery_meter.sql
-- Phase 3 of the R2 blob-storage migration: the ADR-0042 Flow delivery meter. A delivery is metered at
-- link-handoff — the moment fetch_stream_blob_ciphertext issues a fetch URL to a recipient — counted ONCE
-- per recipient per photo, debited from the PUBLISHER, never the receiver, and NEVER on re-blur.
--
-- Additive + backward-compatible -> applied to staging via apply_migration AND committed to git together
-- (ADR-0043). fetch_stream_blob_ciphertext is replaced with the SAME signature (grants preserved). The
-- companion publish_stream_blob signature change (the trailing p_size_bytes param) is 0077, HELD for cutover
-- with the Swift client; until then size_bytes is null and the meter bills 0 — the ledger/once-per-recipient
-- logic is exercised regardless.

-- 1. Per-blob ciphertext size (the bytes billed per unique recipient). Nullable; existing rows -> null -> 0.
alter table public.stream_blob add column if not exists size_bytes bigint;

-- 2. Delivery ledger — the primary key enforces once-per-recipient-per-photo.
create table if not exists public.stream_delivery (
  blob_id              uuid not null references public.stream_blob(id) on delete cascade,
  recipient_account_id uuid not null references public.account(id) on delete cascade,
  delivered_at         timestamptz not null default now(),
  billed_bytes         bigint not null,
  primary key (blob_id, recipient_account_id)
);
alter table public.stream_delivery enable row level security;
revoke all on public.stream_delivery from anon, authenticated;
comment on table public.stream_delivery is
  'ADR-0042 Flow delivery ledger. One row per (blob, recipient); the PK enforces the once-per-recipient-per-photo meter. Written only by fetch_stream_blob_ciphertext (SECURITY DEFINER).';

-- 3. Publisher Flow usage rollup — the minimal accounting surface the pricing/licence work draws down. Keyed
--    by (account, billing period); period is a coarse calendar month here (the licence schema can refine it
--    to the subscription's renewal day without touching the hot path).
create table if not exists public.flow_usage_period (
  account_id   uuid not null references public.account(id) on delete cascade,
  period_start date not null,
  bytes_used   bigint not null default 0,
  updated_at   timestamptz not null default now(),
  primary key (account_id, period_start)
);
alter table public.flow_usage_period enable row level security;
revoke all on public.flow_usage_period from anon, authenticated;
comment on table public.flow_usage_period is
  'ADR-0042 publisher Flow usage rollup (bytes delivered per billing period). The stable seam the Photographer-licence bundle + Expansion Packs draw down; overflow handling (warn/grace/pause new publishing) is the pricing layer, not this counter.';

-- 4. _flow_debit(account, bytes): roll delivered bytes into the publisher's current-period usage. STABLE
--    INTERFACE (account, bytes) — the pricing implementation can back this without touching the hot path.
--    Internal: no client EXECUTE (revoked from PUBLIC); only the SECURITY DEFINER meter calls it.
create or replace function public._flow_debit(p_account uuid, p_bytes bigint)
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
begin
  if p_account is null or p_bytes is null or p_bytes <= 0 then
    return;
  end if;
  insert into public.flow_usage_period (account_id, period_start, bytes_used, updated_at)
  values (p_account, date_trunc('month', now())::date, p_bytes, now())
  on conflict (account_id, period_start)
  do update set bytes_used = public.flow_usage_period.bytes_used + excluded.bytes_used,
                updated_at = now();
end;
$function$;
revoke all on function public._flow_debit(uuid, bigint) from public, anon, authenticated;

-- 5. The meter hook inside fetch_stream_blob_ciphertext. SAME signature as the deployed definition (so the
--    CREATE OR REPLACE preserves grants), with (a) size_bytes read into v_size and (b) the meter block after
--    the five gates, immediately before the return, skipped on the own-blob path. Everything else is
--    verbatim from the live body (X69 0073 shape).
create or replace function public.fetch_stream_blob_ciphertext(p_blob_id uuid)
 returns TABLE(blob_id uuid, click_id uuid, group_key_version_id uuid, storage_path text, wrapped_blob_key_b64 text, face_regions_ciphertext_b64 text, expires_at timestamp with time zone)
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
  v_size        bigint;
begin
  if v_account is null then
    raise exception 'fetch_stream_blob_ciphertext: no authenticated account';
  end if;

  select sb.click_id, sb.state, sb.uploaded_by, sb.size_bytes
    into v_click_id, v_state, v_uploaded_by, v_size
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

  -- ADR-0042 FLOW DELIVERY METER: after the five gates, immediately before the return. Count ONE delivery
  -- per recipient per photo (the stream_delivery PK), debiting the PUBLISHER (v_uploaded_by) this blob's
  -- size. Skipped on the own-blob path (viewing your own publish is not a paid delivery). A re-open finds
  -- the ledger row already present -> not FOUND -> no second debit. fetch_for_reblur carries NO meter (a
  -- privacy op starts no paid clock).
  if not v_is_own then
    insert into public.stream_delivery (blob_id, recipient_account_id, billed_bytes)
      values (p_blob_id, v_account, coalesce(v_size, 0))
      on conflict (blob_id, recipient_account_id) do nothing;
    if found then
      perform public._flow_debit(v_uploaded_by, coalesce(v_size, 0));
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
