-- public.sync_subscription
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0010_licences_billing.sql.
-- True-latest definition taken from 0010_licences_billing.sql.

-- 0010_licences_billing.sql
--
-- Implements docs/data-model.md §7.8 (Family 7 — Licences and billing).
--
-- Photographers pay, subjects do not (§6). sync_subscription is the provider-
-- agnostic idempotent reconcile from StoreKit / web / invoice; the licence
-- functions assign / accept / revoke / transfer the seats a subscription funds.
--
-- Predicates (§8.2): is_licence_owner gates assign / revoke / transfer; the
-- assignee gates accept. sync_subscription is self-scoped (the caller owns the
-- subscription it reconciles). SECURITY DEFINER, empty search_path, schema-
-- qualified; EXECUTE to authenticated only.

-- ---------------------------------------------------------------------------
-- sync_subscription(provider, external_ref, seats, tier, renews_at, trial_ends_at)
--   Provider-agnostic reconcile from StoreKit, web, or invoice (§7.8).
--   IDEMPOTENT: keyed on (provider, external_ref) — the 0004 unique constraint —
--   so re-delivering the same StoreKit transaction updates the existing row in
--   place rather than duplicating it. Self-scoped: the caller is the owner.
--   Reconciles the funded paid-licence count to match `seats`: mints missing
--   unassigned paid seats, and reclaims surplus UNASSIGNED seats (never an
--   assigned, in-use seat — that requires an explicit revoke/transfer).
--   Returns the subscription id.
-- ---------------------------------------------------------------------------
create or replace function public.sync_subscription(
    p_provider      public.subscription_provider,
    p_external_ref  text,
    p_seats         integer,
    p_tier          text default null,
    p_renews_at     timestamptz default null,
    p_trial_ends_at timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_sub_id     uuid;
    v_current    integer;
    v_deficit    integer;
    v_surplus    integer;
begin
    if v_account_id is null then
        raise exception 'sync_subscription: no authenticated principal';
    end if;
    if p_seats < 0 then
        raise exception 'sync_subscription: seats must be >= 0';
    end if;

    -- Upsert the subscription, keyed on (provider, external_ref). Idempotent.
    insert into public.subscription
        (owner_id, provider, external_ref, paid_seat_count, tier, renews_at, trial_ends_at)
    values
        (v_account_id, p_provider, p_external_ref, p_seats, p_tier, p_renews_at, p_trial_ends_at)
    on conflict (provider, external_ref) do update
        set paid_seat_count = excluded.paid_seat_count,
            tier            = excluded.tier,
            renews_at       = excluded.renews_at,
            trial_ends_at   = excluded.trial_ends_at
    returning id into v_sub_id;

    -- Guard against cross-account ref reuse: the row must belong to the caller.
    if not exists (select 1 from public.subscription s where s.id = v_sub_id and s.owner_id = v_account_id) then
        raise exception 'sync_subscription: subscription % is not owned by caller', v_sub_id;
    end if;

    -- Reconcile the funded paid licences to `seats`.
    select count(*) into v_current
      from public.licence l where l.subscription_id = v_sub_id and l.kind = 'paid';

    if v_current < p_seats then
        v_deficit := p_seats - v_current;
        insert into public.licence (kind, owner_id, assignee_id, subscription_id)
        select 'paid', v_account_id, null, v_sub_id
          from generate_series(1, v_deficit);
    elsif v_current > p_seats then
        v_surplus := v_current - p_seats;
        -- Reclaim only UNASSIGNED surplus seats; never pull a seat in use.
        delete from public.licence
         where id in (
             select l.id from public.licence l
              where l.subscription_id = v_sub_id
                and l.kind = 'paid'
                and l.assignee_id is null
              limit v_surplus
         );
    end if;

    -- A41: audited, where since 0010 it wrote nothing. THIS IS THE FUNCTION THAT MINTS
    -- PAID SEATS OUT OF A PROVIDER'S WORD, and it left no record of doing so — the seats
    -- appeared and the only evidence was the seats themselves. It is also, exactly, the
    -- case Carl gave as the reason there is one log: somebody who bought a licence on
    -- Apple and belongs to no Organisation at all. Neither of the two tables that existed
    -- before 0133 could hold this row, which is why it was never written.
    --
    -- IT RECORDS THE RECONCILE'S EFFECT, NOT ITS INPUT. p_seats is what was asked for;
    -- minted and reclaimed are what happened, and on a re-delivered StoreKit transaction
    -- — which is the normal case, since this is idempotent on (provider, external_ref) —
    -- both are zero and the row says so. "The same notification arrived four times and
    -- changed nothing" is a thing an operator needs to be able to see.
    --
    -- external_ref is a provider transaction reference, not a person: it is the only
    -- handle that reconciles our seat count against Apple's, and it is what an operator
    -- has to search on when a subscriber says they paid.
    --
    -- Audience operator. The reconcile is between myClick and a payment provider, and an
    -- Organisation's own funding is sync_organisation_subscription's separate concern.
    perform public._audit_append(
        null, 'subscription.synced', 'subscription', v_sub_id,
        jsonb_build_object('provider', p_provider,
                           'external_ref', p_external_ref,
                           'seats', p_seats,
                           'tier', p_tier,
                           'seats_minted', coalesce(v_deficit, 0),
                           'seats_reclaimed', coalesce(v_surplus, 0)),
        p_audience => 'operator'
    );

    return v_sub_id;
end;
$$;

comment on function public.sync_subscription(public.subscription_provider, text, integer, text, timestamptz, timestamptz) is
    'data-model.md §7.8 / A41 — provider-agnostic idempotent subscription reconcile (keyed on provider+external_ref); funds paid licences. Audited since A41 with the reconcile''s EFFECT (seats minted, seats reclaimed) rather than only its input, so a re-delivered notification that changed nothing says so. This is the function that mints paid seats on a provider''s word and it recorded nothing at all until A41 — and it is precisely the case that motivated one audit log, since a subscriber who belongs to no Organisation had no table that could hold their row.';

-- EXECUTE posture. GRANTED TO NOBODY, AND THAT IS THE POINT.
-- ===========================================================================
-- This function RECONCILES A SUBSCRIPTION'S STATE AND VERIFIES NO RECEIPT. It
-- takes a provider, an external reference and a seat count on the caller's word
-- and mints paid licences from them. Nothing in it checks that a purchase ever
-- happened.
--
-- While it was granted to `authenticated`, any signed-in person could call it
-- straight over PostgREST, outside the app, with an invented external_ref, and
-- issue themselves a permanent paid photographer seat -- which under ADR-0042
-- also carries streaming. That is the whole paid product, free, over HTTP.
--
-- So it is revoked until the billing slice adds an Apple-verified path: App
-- Store Server Notifications, or an edge function that checks Apple's signature
-- on a forwarded transaction. The intended principal is a `service_role` caller
-- that has ALREADY VERIFIED a purchase. A signed-in caller is not that, and no
-- client should ever be able to reach this directly.
--
-- Revoking costs nothing today: StoreKit is not wired and no purchase flow calls
-- this. The Swift wrapper in ApiClient.swift exists but is invoked by nothing.
-- ===========================================================================
revoke all on function public.sync_subscription(public.subscription_provider, text, integer, text, timestamptz, timestamptz) from public, anon, authenticated;
