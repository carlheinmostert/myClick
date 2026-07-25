-- public._stream_entitlement_admits
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0044_stream_publish_and_delivery_gate.sql.
-- True-latest definition taken from 0044_stream_publish_and_delivery_gate.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._stream_entitlement_admits(uuid) from public, anon, authenticated;
