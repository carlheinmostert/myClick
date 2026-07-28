-- public._flow_debit
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0076_flow_delivery_meter.sql.
-- True-latest definition taken from 0076_flow_delivery_meter.sql.

-- 4. _flow_debit(account, bytes): roll delivered bytes into the publisher's current-period usage.
--    STABLE INTERFACE (account, bytes) — unchanged, so the delivery hot path
--    (fetch_stream_blob_ciphertext) is NOT touched by organisation pooling.
--    ADR-0055: routes to the ORGANISATION pool when the publisher holds an
--    organisation photographer seat, otherwise to their personal period.
--
--    The personal branch is byte-for-byte what 0076 shipped. The organisation
--    branch does one thing more: after rolling the bytes in, it calls
--    _organisation_flow_reconcile_exhaustion, which recomputes the seat bundle and
--    stamps or clears exhausted_at. That is what gives ADR-0042 §2.5's warnings a
--    denominator and its grace window a start instant, and it is a second
--    statement rather than part of the upsert because consumed_gb is a stored
--    generated column: it only carries the post-debit value once the upsert has
--    completed.
--
--    period_end is written on INSERT only. A period row's window never changes,
--    and rewriting it on every conflict would be a write with no meaning.
--
--    THE INSERT CARRIES NO PACK COLUMNS AND THAT IS CORRECT, NOT AN OMISSION.
--    The prepaid Flow Expansion Pack lives on its own per-organisation row
--    (public.organisation_flow_pack), because its runway is roughly twelve months
--    and a pack kept on this monthly row was destroyed every time this INSERT
--    minted a new month. This function therefore neither reads nor writes the pack:
--    the reconcile it calls on the next line resolves the live headroom through
--    _organisation_flow_pack_available, and duplicating that read here would be the
--    second ledger the design refuses to build.
--    Internal: no client EXECUTE (revoked from PUBLIC); only the SECURITY DEFINER meter calls it.
create or replace function public._flow_debit(p_account uuid, p_bytes bigint)
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_org    uuid;
  v_period date := date_trunc('month', now())::date;
begin
  if p_account is null or p_bytes is null or p_bytes <= 0 then
    return;
  end if;

  v_org := public._flow_pool_for_publisher(p_account);

  if v_org is not null then
    insert into public.organisation_flow_period
        (organisation_id, period_start, period_end, bytes_used, bundled_gb, updated_at)
    values
        (v_org,
         v_period,
         (date_trunc('month', now()) + interval '1 month')::date,
         p_bytes,
         public._organisation_flow_bundled_gb(v_org),
         now())
    on conflict (organisation_id, period_start)
    do update set bytes_used = public.organisation_flow_period.bytes_used + excluded.bytes_used,
                  updated_at = now();

    perform public._organisation_flow_reconcile_exhaustion(v_org, v_period);
    return;
  end if;

  insert into public.flow_usage_period (account_id, period_start, bytes_used, updated_at)
  values (p_account, v_period, p_bytes, now())
  on conflict (account_id, period_start)
  do update set bytes_used = public.flow_usage_period.bytes_used + excluded.bytes_used,
                updated_at = now();
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._flow_debit(uuid, bigint) from public, anon, authenticated;
