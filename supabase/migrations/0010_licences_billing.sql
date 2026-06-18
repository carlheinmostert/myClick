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

    return v_sub_id;
end;
$$;

comment on function public.sync_subscription(public.subscription_provider, text, integer, text, timestamptz, timestamptz) is
    'data-model.md §7.8 — provider-agnostic idempotent subscription reconcile (keyed on provider+external_ref); funds paid licences.';

-- ---------------------------------------------------------------------------
-- assign_licence(licence_id, assignee_account_id)
--   Assigns a seat (§7.8; usually bundled into propose_capture's offer).
--   Owner-gated. Sets assignee_id. Idempotent. The two-sided accept half is
--   accept_licence. The target account must exist.
-- ---------------------------------------------------------------------------
create or replace function public.assign_licence(
    p_licence_id          uuid,
    p_assignee_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'assign_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_assignee_account_id and a.closed_at is null) then
        raise exception 'assign_licence: assignee account % does not exist', p_assignee_account_id;
    end if;

    update public.licence set assignee_id = p_assignee_account_id where id = p_licence_id;
end;
$$;

comment on function public.assign_licence(uuid, uuid) is
    'data-model.md §7.8 — assigns a licence seat to an account (is_licence_owner-gated).';

-- ---------------------------------------------------------------------------
-- accept_licence(licence_id)  [2]
--   Accepts an assigned seat (§7.8; bundled with accept_capture). Assignee-
--   gated: the caller must be the licence's assignee. v1 acceptance is the
--   assignee confirming the assignment; the assignment is already recorded, so
--   acceptance is a validated, idempotent acknowledgement. (No separate
--   "accepted" column in 2a; assignment + assignee-confirmation is the contract.)
-- ---------------------------------------------------------------------------
create or replace function public.accept_licence(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_assignee(p_licence_id) then
        raise exception 'accept_licence: caller is not the assignee of %', p_licence_id;
    end if;
    -- Assignee confirms. Idempotent no-op beyond the validated gate in v1.
    return;
end;
$$;

comment on function public.accept_licence(uuid) is
    'data-model.md §7.8 [2] — assignee accepts an assigned seat (is_assignee-gated; idempotent).';

-- ---------------------------------------------------------------------------
-- revoke_licence(licence_id)
--   Revokes a seat (§7.8). Owner-gated. Unassigns (assignee_id := null). The
--   seat remains owned and re-assignable. Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.revoke_licence(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'revoke_licence: caller does not own licence %', p_licence_id;
    end if;
    update public.licence set assignee_id = null where id = p_licence_id;
end;
$$;

comment on function public.revoke_licence(uuid) is
    'data-model.md §7.8 — revokes (unassigns) a licence seat (is_licence_owner-gated; idempotent).';

-- ---------------------------------------------------------------------------
-- transfer_licence(licence_id, new_assignee)
--   Re-assigns a seat (§7.8). Owner-gated. Re-points assignee_id. The new
--   assignee must exist. Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.transfer_licence(
    p_licence_id   uuid,
    p_new_assignee uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'transfer_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_new_assignee and a.closed_at is null) then
        raise exception 'transfer_licence: new assignee account % does not exist', p_new_assignee;
    end if;
    update public.licence set assignee_id = p_new_assignee where id = p_licence_id;
end;
$$;

comment on function public.transfer_licence(uuid, uuid) is
    'data-model.md §7.8 — re-assigns a licence seat to a new account (is_licence_owner-gated).';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.sync_subscription(public.subscription_provider, text, integer, text, timestamptz, timestamptz) from public, anon;
revoke execute on function public.assign_licence(uuid, uuid)     from public, anon;
revoke execute on function public.accept_licence(uuid)           from public, anon;
revoke execute on function public.revoke_licence(uuid)           from public, anon;
revoke execute on function public.transfer_licence(uuid, uuid)   from public, anon;

grant execute on function public.sync_subscription(public.subscription_provider, text, integer, text, timestamptz, timestamptz) to authenticated;
grant execute on function public.assign_licence(uuid, uuid)      to authenticated;
grant execute on function public.accept_licence(uuid)            to authenticated;
grant execute on function public.revoke_licence(uuid)            to authenticated;
grant execute on function public.transfer_licence(uuid, uuid)    to authenticated;
