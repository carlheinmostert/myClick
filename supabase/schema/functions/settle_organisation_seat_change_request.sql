-- public.settle_organisation_seat_change_request
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- settle_organisation_seat_change_request(request, note)
-- OPERATOR ONLY — granted to NOBODY, reachable with the service role and no other
-- way, exactly like credit_organisation_flow_pack, set_organisation_discount and
-- sync_organisation_subscription.
--
-- WITHOUT THIS THE REQUEST LOOP NEVER CLOSES. An admin can ask and can change their
-- mind; somebody has to be able to say "done". Until there is a payment rail that is
-- a human with the service role, and the ACL is what says so — there is no gate
-- inside the body because there is no client role that could ever reach it.
--
-- IT MARKS THE REQUEST FULFILLED AND DOES NOT MINT A SEAT. Seats are minted by
-- sync_organisation_subscription, which reconciles them from the subscription, and
-- that is deliberately a separate act: this row records what was ASKED FOR, and
-- conflating it with what was DONE would leave nothing to compare against when they
-- differ.
--
-- IDEMPOTENT on 'open', and the audit append is gated on a row actually changing, so
-- settling twice records one event. An already-withdrawn request cannot be settled,
-- which falls out of the same predicate.
-- ---------------------------------------------------------------------------
create or replace function public.settle_organisation_seat_change_request(
    p_request_id uuid,
    p_note       text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org     uuid;
    v_changed boolean := false;
begin
    if p_request_id is null then
        raise exception 'settle_organisation_seat_change_request: no request was named';
    end if;

    select q.organisation_id into v_org
      from public.organisation_seat_change_request q
     where q.id = p_request_id;
    if v_org is null then
        raise exception 'settle_organisation_seat_change_request: request % does not exist', p_request_id;
    end if;

    update public.organisation_seat_change_request
       set state        = 'fulfilled',
           settled_at   = now(),
           settled_note = p_note
     where id = p_request_id
       and state = 'open';

    get diagnostics v_changed = row_count;

    if v_changed then
        perform public._audit_append(
            null, 'organisation.seat_change_fulfilled', 'organisation', v_org,
            jsonb_build_object('request_id', p_request_id)
        );
        perform public._organisation_audit_append(
            v_org,
            'organisation.seat_change_fulfilled',
            jsonb_build_object('request_id', p_request_id)
        );
    end if;
end;
$$;

comment on function public.settle_organisation_seat_change_request(uuid, text) is
    'OPERATOR ONLY, granted to nobody — closes out an Organisation seat-change request as fulfilled. It records that somebody acted on the request; it does NOT mint or retire a seat, because what was asked for and what was done are deliberately two facts and conflating them would leave nothing to compare when they differ. Idempotent on open, audited only when a row actually changed. The gate is the ACL: no client role can reach it, which is why there is none in the body.';

-- The gate. No grant to anything, matching credit_organisation_flow_pack.
revoke all on function public.settle_organisation_seat_change_request(uuid, text) from public, anon, authenticated;
