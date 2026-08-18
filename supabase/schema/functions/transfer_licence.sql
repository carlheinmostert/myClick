-- public.transfer_licence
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

-- ---------------------------------------------------------------------------
-- transfer_licence(licence_id, new_assignee)
--   Re-assigns a seat (§7.8). Owner-gated. Re-points assignee_id. The new
--   assignee must exist. Idempotent.
--
--   ADR-0055 adds two things, and nothing else here changes.
--
--   1. AN ORGANISATION STREAMING SEAT CANNOT BE HANDED OUT THROUGH THIS FUNCTION.
--      It writes licence.assignee_id and nothing else, so moving a receive-only
--      seat here produces a seat the school is billed for that funds no
--      entitlement at all — counted by list_organisation_seats, counted by D4's
--      assigned-seat pre-flight so the school can no longer cancel it, and counted
--      by the release helper's D3 survivor probe as a live funder, while the
--      person holding it receives nothing. Nothing reconciles that state later:
--      _stream_entitlement_admits reads entitlement status alone and no read RPC
--      joins a seat to an entitlement. sponsor_stream_seat writes both halves in
--      one call and is the only path that may assign one. Fail loud instead.
--
--   2. THE ENTITLEMENT FOLLOWS THE SEAT. It releases the OLD assignee's sponsored
--      receive entitlement. Without this, a transfer left the previous holder
--      entitled AND made the new one entitled — one seat, two live entitlements.
--      The `is distinct from` guard means re-transferring to the same account stays
--      a true no-op and does not lapse somebody who still holds the seat.
--
--      With guard 1 in place the helper is a no-op on every seat this function can
--      now move — it returns 0 for a photographer seat and for a personal seat.
--      That is deliberate defence in depth, exactly as in propose_capture: it keeps
--      this path correct if a third product is ever added or guard 1 is loosened,
--      and it has a live consequence today in the negative — moving a staffer's
--      PHOTOGRAPHER seat must NOT lapse a receive entitlement that a DIFFERENT seat
--      funds, and routing through the helper, which reads the moved seat's own
--      product, is what guarantees that.
--
--   The row is locked in the same statement that reads assignee_id (lock order:
--   LICENCE, then STREAM_ENTITLEMENT inside the helper).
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
declare
    v_previous uuid;
    v_org      uuid;
    v_product  public.licence_product;
    v_kind     public.licence_kind;
    v_held     uuid;
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'transfer_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_new_assignee and a.closed_at is null) then
        raise exception 'transfer_licence: new assignee account % does not exist', p_new_assignee;
    end if;

    select l.assignee_id, l.organisation_id, l.product, l.kind, l.held_for_invitation_id
      into v_previous, v_org, v_product, v_kind, v_held
      from public.licence l
     where l.id = p_licence_id
       for update;

    if v_org is not null and v_product = 'streaming' then
        raise exception 'transfer_licence: licence % is an organisation streaming seat; use sponsor_stream_seat, which assigns the seat and lights the receive entitlement together', p_licence_id;
    end if;

    -- A HELD SEAT IS REFUSED EVEN HERE, AND THIS IS THE ONE PLACE THAT NEEDS SAYING
    -- WHY (0117). This function is deliberately unguarded on the OCCUPIED slot —
    -- re-pointing a seat somebody holds is its entire job, and assign_licence sends
    -- callers here to do it deliberately. A RESERVATION is not an assignment: it is
    -- a seat an admin allocated to somebody who has been invited and has not
    -- arrived, and there is a named path to release it
    -- (set_organisation_invitation_licence with no product). Letting a transfer eat
    -- it silently would leave the invitee joining to nothing, with no record of the
    -- seat they were promised — the very displacement this function makes explicit
    -- for accounts. So the takeover stays deliberate and the reservation is refused
    -- rather than absorbed. A LAPSED reservation is not defended and its dead
    -- pointer is cleared by the UPDATE below.
    if v_held is not null and public._organisation_invitation_is_live(v_held) then
        raise exception 'transfer_licence: seat % is being held for somebody who has been invited but has not joined yet; release that reservation first', p_licence_id
            using errcode = 'insufficient_privilege';
    end if;

    -- AT MOST ONE PAID LICENCE PER (ACCOUNT, PRODUCT) (founder decision 2026-08-09;
    -- docs/data-model.md §7.8). This function is deliberately UNGUARDED on the
    -- occupied slot -- moving a seat somebody holds is its whole job -- and this guard
    -- is not that guard. It is about the DESTINATION: moving a seat into an account
    -- that already holds a paid seat of the same product is the second-seat case,
    -- however deliberate the move was. 0119's index would refuse it as a 23505 anyway;
    -- this is the sentence in front of it, and it never names the other Organisation.
    --
    -- §7.8's own consequence paragraph is what this makes true: a cross-Organisation
    -- handover is revoke-then-assign, with a gap between, because this function moves
    -- a seat WITHIN one Organisation and cannot cross the boundary.
    --
    -- `l.id <> p_licence_id` keeps re-transferring to the current holder a no-op.
    if v_kind = 'paid'
       and exists (select 1 from public.licence l
                    where l.assignee_id = p_new_assignee
                      and l.kind        = 'paid'
                      and l.product     = v_product
                      and l.id         <> p_licence_id) then
        raise exception 'transfer_licence: account % already holds a % licence, so this seat cannot be moved to them',
            p_new_assignee, v_product
            using errcode = 'insufficient_privilege';
    end if;

    -- A21: moving an Organisation photographer seat onto somebody who still holds
    -- an Organisation streaming seat would hit 0124's index. Drop streaming first.
    -- transfer_licence already refuses Organisation streaming seats outright, so
    -- the converse (streaming onto a photographer) cannot reach here for org seats.
    if v_org is not null and v_product = 'photographer' then
        perform public._drop_organisation_streaming_for_photographer(p_new_assignee);
    end if;

    update public.licence
       set assignee_id            = p_new_assignee,
           held_for_invitation_id = null
     where id = p_licence_id;

    if v_previous is distinct from p_new_assignee then
        perform public._release_sponsored_receive(p_licence_id, v_previous);
    end if;

    -- A41: audited, where since 0010 it wrote nothing. BOTH ENDS ON ONE ROW, because a
    -- transfer is the one licence act that is only legible as a pair: this function is
    -- deliberately unguarded on the occupied slot — re-pointing a seat somebody holds is
    -- its entire job — so "who lost it" and "who got it" are equally the event, and a row
    -- naming only the arrival would describe a displacement as a grant.
    --
    -- Audience operator, no Organisation named — see accept_licence's header.
    perform public._audit_append(
        null, 'licence.transferred', 'licence', p_licence_id,
        jsonb_build_object('previous_assignee_id', v_previous,
                           'assignee_id', p_new_assignee,
                           'product', v_product,
                           'kind', v_kind),
        p_audience => 'operator'
    );
end;
$$;

comment on function public.transfer_licence(uuid, uuid) is
    'data-model.md §7.8 / ADR-0055 — re-assigns a licence seat to a new account (is_licence_owner-gated). Refuses an organisation streaming seat outright, because handing one out without the matching entitlement write bills the organisation for a seat that funds nothing; sponsor_stream_seat is the only path that may assign one. Locks the seat row before reading its assignee, and the previous assignee''s sponsored receive entitlement is released with the seat. Deliberately UNGUARDED on the occupied slot — re-pointing a seat somebody holds is its whole job — but it REFUSES a move into an account that already holds a PAID seat of the same product (founder decision 2026-08-09, docs/data-model.md §7.8; the readable half of 0119''s index, never naming the other Organisation), which is what makes a cross-Organisation handover revoke-then-assign. It still REFUSES a seat HELD for a live invitation (0117): a reservation is not an assignment, it has a named release path, and absorbing it silently would leave the invitee joining to nothing. A lapsed reservation is cleared by the transfer.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.transfer_licence(uuid, uuid)   from public, anon;
grant execute on function public.transfer_licence(uuid, uuid)    to authenticated;
