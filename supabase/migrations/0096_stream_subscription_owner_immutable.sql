-- ---------------------------------------------------------------------------
-- 0096 — sync_stream_subscription must not let a replayed StoreKit reconcile
--        steal a subscription row's ownership (security finding DUP-2)
-- ---------------------------------------------------------------------------
-- The parent receive-subscription reconcile `sync_stream_subscription` upserts a
-- `public.subscription` row keyed on (provider, external_ref) and is EXECUTE to
-- `authenticated`. Its on-conflict clause included `owner_id = excluded.owner_id`,
-- so any authenticated caller who replayed the SAME (provider, external_ref) as an
-- existing row re-pointed `owner_id` to themselves — a cross-account billing-guard
-- defeat (subscription/ownership takeover). It is directly callable today; only
-- victim rows were absent.
--
-- Its sibling `sync_subscription` (0010) already models this correctly: owner_id is
-- absent from the do-update SET, and an explicit guard rejects a resolve to a row
-- owned by a different account. This migration converges `sync_stream_subscription`
-- onto that safe model:
--   1. Drop `owner_id` from the on-conflict SET list — ownership is immutable.
--   2. Add the ownership guard: if the resolved row is not owned by the caller,
--      raise (errcode 42501, insufficient_privilege) rather than silently taking
--      it over. Legitimate same-owner re-syncs (updating tier / renews_at /
--      trial_ends_at / entitlement) are unaffected.
--
-- CRITICAL — `create or replace`, never `drop` + `create`, so the existing ACL is
-- preserved; the revoke/grant posture is restated belt-and-braces (authenticated
-- only; public + anon revoked). The canonical source of truth for this function is
-- supabase/schema/functions/sync_stream_subscription.sql (ADR-0050); this migration
-- restates its body verbatim.
--
-- Idempotent; safe to re-run.
-- ---------------------------------------------------------------------------

create or replace function public.sync_stream_subscription(
  p_provider      public.subscription_provider,
  p_external_ref  text,
  p_tier          text,
  p_renews_at     timestamptz,
  p_trial_ends_at timestamptz
)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_account uuid := auth.uid();
  v_sub_id  uuid;
begin
  if v_account is null then
    raise exception 'sync_stream_subscription: no authenticated account';
  end if;
  if p_external_ref is null then
    raise exception 'sync_stream_subscription: external_ref must be non-null'
      using errcode = '23502';
  end if;

  -- Upsert the Subscription row, idempotent on the (provider, external_ref) key.
  -- The caller owns this subscription. A repeated StoreKit reconcile updates the
  -- tier / renews_at / trial_ends_at in place (no duplicate rows).
  --
  -- owner_id is IMMUTABLE on conflict: it is deliberately absent from the do-update
  -- SET list so a replayed (provider, external_ref) can never re-point ownership to
  -- the caller. This matches sync_subscription's owner-immutability model and closes
  -- the cross-account billing-guard takeover (DUP-2). A mismatched owner is rejected
  -- by the ownership guard below, not silently taken over.
  insert into public.subscription (owner_id, provider, external_ref, tier, renews_at, trial_ends_at)
  values (v_account, p_provider, p_external_ref, p_tier, p_renews_at, p_trial_ends_at)
  on conflict (provider, external_ref) do update
    set tier          = excluded.tier,
        renews_at     = excluded.renews_at,
        trial_ends_at = excluded.trial_ends_at
  returning id into v_sub_id;

  -- Guard against cross-account ref reuse: the resolved row must belong to the caller.
  -- Because owner_id is not overwritten on conflict, a subscription owned by a
  -- different account keeps its original owner and this guard rejects the reconcile
  -- (matches sync_subscription). Legitimate same-owner re-syncs pass unaffected.
  if not exists (
    select 1 from public.subscription s
     where s.id = v_sub_id and s.owner_id = v_account
  ) then
    raise exception 'sync_stream_subscription: subscription % is not owned by caller', v_sub_id
      using errcode = '42501';
  end if;

  -- Write the caller's StreamEntitlement to active / own_subscription, linking the
  -- subscription. Upsert idempotent on account_id (the entitlement PK).
  --
  -- Family-shared shadowing: an ACTIVE seat (own_subscription OR a previously-granted
  -- family_shared) always resolves to 'active' and shadows a concurrent personal trial
  -- -> a member who was in 'trial' is lifted to 'active' here. We never DOWNGRADE an
  -- existing family_shared active source to own_subscription if it was already active;
  -- but reconciling the caller's OWN purchase canonically sets source='own_subscription'.
  --
  -- trial_started_at / trial_expires_at are LEFT UNTOUCHED: the app-managed 30-day trial
  -- clock is started only by the first authorized fetch, never by this reconcile.
  insert into public.stream_entitlement (account_id, status, source, subscription_id, updated_at)
  values (v_account, 'active', 'own_subscription', v_sub_id, now())
  on conflict (account_id) do update
    set status          = 'active',                 -- active shadows any trial
        source          = 'own_subscription',
        subscription_id = excluded.subscription_id,
        updated_at      = now();
        -- deliberately NO write to trial_started_at / trial_expires_at
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.sync_stream_subscription(public.subscription_provider, text, text, timestamptz, timestamptz) from public;
revoke all on function public.sync_stream_subscription(public.subscription_provider, text, text, timestamptz, timestamptz) from anon;
grant execute on function public.sync_stream_subscription(public.subscription_provider, text, text, timestamptz, timestamptz) to authenticated;
