-- public.sync_stream_subscription
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0047_receive_scope_and_subscription.sql.
-- True-latest definition taken from 0047_receive_scope_and_subscription.sql.

-- ---------------------------------------------------------------------
-- sync_stream_subscription: StoreKit reconcile for the parent receive subscription.
-- Upserts the caller's Subscription row (keyed (provider, external_ref)) and writes
-- the caller's StreamEntitlement to status='active', source='own_subscription',
-- linking subscription_id. Resolves family_shared shadowing: an active seat
-- (own or family-shared) wins over a personal trial -> resolves to active.
-- MUST NOT set trial_started_at. ADR-0042 changed WHY: the 30-day clock used to be
-- started lazily by the first authorized fetch (§11 trial bootstrap / data-model
-- §7.10), and that bootstrap is gone. The trial is now the free PHOTOGRAPHER licence
-- create_account issues at signup, measured from licence.created_at, so NOTHING
-- writes trial_started_at any more and this reconcile writing it would invent a
-- second clock rather than merely start one early.
-- ---------------------------------------------------------------------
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
  -- trial_started_at / trial_expires_at are LEFT UNTOUCHED. Rows carrying them still
  -- exist (they were written by the pre-ADR-0042 lazy bootstrap, and _stream_entitlement_admits
  -- still honours an in-window one), so this reconcile must not disturb them; but nothing
  -- writes them any more, and this reconcile least of all.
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

-- EXECUTE posture. GRANTED TO NOBODY, AND THAT IS THE POINT.
-- ===========================================================================
-- This function RECONCILES A SUBSCRIPTION'S STATE AND VERIFIES NO RECEIPT. It
-- takes a provider, an external reference and a tier on the caller's word and
-- writes stream_entitlement to ('active', 'own_subscription') from them. Nothing
-- in it checks that a purchase ever happened.
--
-- While it was granted to `authenticated`, any signed-in person could call it
-- straight over PostgREST, outside the app, with an invented external_ref, and
-- hand themselves permanent paid receive -- the R49 product, free, over HTTP,
-- with no expiry to run out.
--
-- So it is revoked until the billing slice adds an Apple-verified path: App
-- Store Server Notifications, or an edge function that checks Apple's signature
-- on a forwarded transaction. The intended principal is a `service_role` caller
-- that has ALREADY VERIFIED a purchase. A signed-in caller is not that, and no
-- client should ever be able to reach this directly.
--
-- Revoking costs nothing today: StoreKit is not wired and no purchase flow calls
-- this. SupabaseStreamRelayApiClient.syncStreamSubscription exists but is
-- invoked by nothing outside test doubles.
-- ===========================================================================
revoke all on function public.sync_stream_subscription(public.subscription_provider, text, text, timestamptz, timestamptz) from public, anon, authenticated;
