-- public.sync_organisation_subscription
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- sync_organisation_subscription(org, external_ref, photographer_seats,
--                                streaming_seats, tier, renews_at) -> sub id
-- The organisation sibling of sync_subscription. Admin-gated, idempotent on
-- (provider, external_ref), provider is always 'web'. Reconciles seat counts
-- PER PRODUCT: mints missing seats, and reclaims only UNASSIGNED surplus — an
-- in-use seat is never pulled out from under its holder.
--
-- A DOWNGRADE BELOW THE ASSIGNED COUNT RAISES. Founder decision D4, 2026-07-28.
-- The inherited sync_subscription deletes only surplus seats with a null
-- assignee_id and falls through silently when the surplus is smaller than the
-- shortfall. That was harmless while every seat was a capture seat: an unreclaimed
-- capture seat confers nothing the server pays for. It stops being harmless the
-- moment a seat funds a RECEIVE entitlement, because the delivery gate reads
-- entitlement status alone and never looks at a licence or a subscription. A
-- school syncing (org, ref, 0, 0) would record zero paid seats while five
-- sponsored parents kept receiving indefinitely, with nothing anywhere to
-- reconcile it later. So the shortfall is made explicit instead: the pre-flight
-- below counts assigned seats per product BEFORE anything is written and raises,
-- naming the product and the number that must be withdrawn or revoked first. No
-- silent fallback; the admin fixes it, and the same rule applies to photographer
-- seats so the two products do not diverge.
--
-- The pre-flight runs before the subscription upsert on purpose. A raise inside
-- the loop would roll the whole call back anyway, but validating first means the
-- error is about the request rather than about a half-applied reconcile.
--
-- IT LOCKS, IN THE ORDER THE HIERARCHY NAMES: ORGANISATION, THEN LICENCE. The D4
-- pre-flight counts rows it does not write and the surplus DELETE writes rows it
-- did not count, which is the same write-skew shape set_organisation_role is
-- locked against. Unlocked, a sponsor_stream_seat committing between the count and
-- the DELETE assigns one of the seats the pre-flight counted as free, the DELETE
-- matches fewer rows than the surplus, and paid_seat_count has already been
-- lowered by the upsert — precisely the state D4 exists to make impossible. So the
-- organisation row is locked first (which makes this mutually exclusive with the
-- governance trio and with the D1 seat sweep), and then every seat on this
-- subscription is locked in a stable id order before anything is counted.
--
-- AND THE DELETE CHECKS ITS OWN ROW COUNT ANYWAY. The lock is the fix; the count
-- check is what makes the failure LOUD rather than silent if the lock is ever
-- removed, reordered or defeated by a path nobody anticipated. An under-run raises
-- and the whole call rolls back. No silent fallback.
--
-- The audit append is unconditional, deliberately, and this differs from
-- revoke_organisation_invitation on purpose: a reconcile RECORDS THE ACT of an
-- administrator asserting a seat count, exactly as withdraw_stream_sponsorship
-- audits the act of withdrawing whether or not anything lapsed. "The admin asked
-- for 3 and 5 again" is a fact worth keeping; it is not a claim that anything
-- changed.
-- ---------------------------------------------------------------------------
create or replace function public.sync_organisation_subscription(
    p_organisation_id    uuid,
    p_external_ref       text,
    p_photographer_seats integer,
    p_streaming_seats    integer,
    p_tier               text default null,
    p_renews_at          timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sub_id   uuid;
    v_owner    uuid;
    v_product  public.licence_product;
    v_want     integer;
    v_have     integer;
    v_assigned integer;
    v_deleted  integer;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'sync_organisation_subscription: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;
    if p_external_ref is null or btrim(p_external_ref) = '' then
        raise exception 'sync_organisation_subscription: external_ref must be non-empty'
            using errcode = '23502';
    end if;
    if p_photographer_seats < 0 or p_streaming_seats < 0 then
        raise exception 'sync_organisation_subscription: seat counts must be >= 0';
    end if;

    -- LOCK ORDER STEP 1 — ORGANISATION. Serialises this reconcile against the
    -- governance trio and against remove_organisation_member's D1 seat sweep.
    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    -- PRE-FLIGHT (D4): refuse a downgrade that would strand assigned seats.
    select s.id into v_sub_id
      from public.subscription s
     where s.provider = 'web' and s.external_ref = p_external_ref;

    if v_sub_id is not null then
        -- LOCK ORDER STEP 2 — LICENCE. Every seat on this subscription, in a stable
        -- id order so two reconciles can never take them in opposite orders, held
        -- from before the count until the transaction ends. This is what stops a
        -- concurrent assignment turning the surplus DELETE below into an under-run.
        perform 1 from public.licence l
          where l.subscription_id = v_sub_id
          order by l.id
            for update;

        foreach v_product in array array['photographer', 'streaming']::public.licence_product[]
        loop
            v_want := case when v_product = 'photographer'
                           then p_photographer_seats else p_streaming_seats end;

            -- OUT OF THE POOL, NOT MERELY ASSIGNED (0117). A seat HELD for somebody
            -- who has been invited cannot be reclaimed by a downgrade either, so it
            -- counts here. Without this the D4 pre-flight passes on a downgrade it
            -- exists to refuse, and the DELETE below then eats the reservation.
            select count(*) into v_assigned
              from public.licence l
             where l.subscription_id = v_sub_id
               and l.product = v_product
               and not public._seat_is_spare(l.assignee_id, l.held_for_invitation_id);

            if v_want < v_assigned then
                raise exception 'sync_organisation_subscription: cannot reduce % seats to % — % are still assigned or held for somebody invited; withdraw, revoke or release % of them first',
                    v_product, v_want, v_assigned, v_assigned - v_want
                    using errcode = 'check_violation';
            end if;
        end loop;
    end if;

    insert into public.subscription
        (organisation_id, provider, external_ref, paid_seat_count, tier, renews_at)
    values
        (p_organisation_id, 'web', p_external_ref,
         p_photographer_seats + p_streaming_seats, p_tier, p_renews_at)
    on conflict (provider, external_ref) do update
        set paid_seat_count = excluded.paid_seat_count,
            tier            = excluded.tier,
            renews_at       = excluded.renews_at
    returning id into v_sub_id;

    -- Owner immutability: refuse a replay that belongs to somebody else.
    select s.organisation_id into v_owner
      from public.subscription s where s.id = v_sub_id;
    if v_owner is distinct from p_organisation_id then
        raise exception 'sync_organisation_subscription: subscription % is not owned by %', v_sub_id, p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    foreach v_product in array array['photographer', 'streaming']::public.licence_product[]
    loop
        v_want := case when v_product = 'photographer'
                       then p_photographer_seats else p_streaming_seats end;

        select count(*) into v_have
          from public.licence l
         where l.subscription_id = v_sub_id and l.product = v_product;

        if v_have < v_want then
            insert into public.licence (kind, owner_id, organisation_id, assignee_id, subscription_id, product)
            select 'paid', null, p_organisation_id, null, v_sub_id, v_product
              from generate_series(1, v_want - v_have);
        elsif v_have > v_want then
            -- Only SPARE seats are ever deleted, and since 0117 spare means
            -- _seat_is_spare rather than `assignee_id is null` — a seat HELD for a
            -- live invitation is out of the pool and must survive a downgrade
            -- exactly as an assigned one does. This is the single most dangerous
            -- line in the reservable-seat change: `assignee_id is null` here would
            -- happily DELETE a reserved seat, and the row-count check below would
            -- NOT fire, because the delete succeeds — it just eats the wrong rows.
            -- The invitee would arrive to a seat that no longer exists, with no
            -- error anywhere and nothing to reconcile against.
            --
            -- The pre-flight above counted the out-of-pool seats under the licence
            -- lock this function still holds, so the spare surplus is large enough
            -- and this delete does not under-run. The row-count check below is not
            -- redundant: it is what makes an under-run LOUD if that lock is ever
            -- removed, reordered or defeated by a path nobody anticipated. Silently
            -- deleting fewer rows than the surplus is the exact failure D4 exists to
            -- prevent — the subscription would record a seat count it does not hold
            -- while the leftover assigned seats kept funding live receive
            -- entitlements, and _stream_entitlement_admits reads entitlement status
            -- alone, so nothing anywhere would reconcile it later.
            delete from public.licence
             where id in (
                 select l.id from public.licence l
                  where l.subscription_id = v_sub_id
                    and l.product = v_product
                    and public._seat_is_spare(l.assignee_id, l.held_for_invitation_id)
                  limit v_have - v_want
             );
            get diagnostics v_deleted = row_count;
            if v_deleted <> v_have - v_want then
                raise exception 'sync_organisation_subscription: could not reclaim % surplus % seats (only % were unassigned); a seat was assigned concurrently — retry',
                    v_have - v_want, v_product, v_deleted
                    using errcode = '40001';
            end if;
        end if;
    end loop;

    perform public._audit_append(
        null, 'organisation.subscription_synced', 'organisation', p_organisation_id,
        jsonb_build_object('photographer_seats', p_photographer_seats,
                           'streaming_seats', p_streaming_seats)
    );

    return v_sub_id;
end;
$$;

comment on function public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz) is
    'ADR-0055 — organisation seat reconcile. Admin-gated, idempotent on (provider, external_ref); reclaims only SPARE surplus seats — unassigned AND not held for a live invitation (0117''s _seat_is_spare) — and RAISES rather than under-deleting when the requested count for a product is below the number still assigned OR held. Both clauses used to say merely "unassigned" and "still assigned", which described the pre-0117 predicate and would have told a reader that a held seat is reclaimable: it is not, and the DELETE that would have eaten one is the single most dangerous line in the reservable-seat change. Locks the organisation row and then the subscription''s seat rows, in that order, so a concurrent assignment cannot make the surplus DELETE under-run; the DELETE checks its own row count and raises if it ever does. A seat that funds a receive entitlement must be withdrawn deliberately, not cancelled out from under a parent.';

-- EXECUTE posture. GRANTED TO NOBODY, AND THAT IS THE POINT.
-- ===========================================================================
-- This function RECONCILES A SUBSCRIPTION'S STATE AND VERIFIES NO RECEIPT. It
-- takes an external reference and two seat counts on the caller's word and mints
-- that many paid organisation seats. Nothing in it checks that a purchase ever
-- happened, and the admin gate does not help: is_organisation_admin only asks
-- WHOSE seats these are, never whether anybody paid for them.
--
-- While it was granted to `authenticated`, anyone who could create an
-- organisation -- which is any signed-in person -- could then call this straight
-- over PostgREST, outside the console, with an invented external_ref, and mint
-- themselves an unlimited number of photographer and streaming seats to hand out
-- across the whole product.
--
-- So it is revoked until the billing slice adds a verified path: App Store
-- Server Notifications for the Apple products, or an edge function that checks
-- the provider's signature on a forwarded transaction for the web and invoice
-- ones. The intended principal is a `service_role` caller that has ALREADY
-- VERIFIED a purchase. A signed-in caller is not that, and no client should ever
-- be able to reach this directly.
--
-- Revoking costs nothing today: no billing flow calls this. The console reads
-- its seat inventory but never reconciles it -- see the note in web/console/api.js.
-- ===========================================================================
revoke all on function public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz) from public, anon, authenticated;
