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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._flow_debit(uuid, bigint) from public, anon, authenticated;
