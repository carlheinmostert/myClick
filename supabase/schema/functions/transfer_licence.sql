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
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'transfer_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_new_assignee and a.closed_at is null) then
        raise exception 'transfer_licence: new assignee account % does not exist', p_new_assignee;
    end if;

    select l.assignee_id, l.organisation_id, l.product
      into v_previous, v_org, v_product
      from public.licence l
     where l.id = p_licence_id
       for update;

    if v_org is not null and v_product = 'streaming' then
        raise exception 'transfer_licence: licence % is an organisation streaming seat; use sponsor_stream_seat, which assigns the seat and lights the receive entitlement together', p_licence_id;
    end if;

    update public.licence set assignee_id = p_new_assignee where id = p_licence_id;

    if v_previous is distinct from p_new_assignee then
        perform public._release_sponsored_receive(p_licence_id, v_previous);
    end if;
end;
$$;

comment on function public.transfer_licence(uuid, uuid) is
    'data-model.md §7.8 / ADR-0055 — re-assigns a licence seat to a new account (is_licence_owner-gated). Refuses an organisation streaming seat outright, because handing one out without the matching entitlement write bills the organisation for a seat that funds nothing; sponsor_stream_seat is the only path that may assign one. Locks the seat row before reading its assignee, and the previous assignee''s sponsored receive entitlement is released with the seat.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.transfer_licence(uuid, uuid)   from public, anon;
grant execute on function public.transfer_licence(uuid, uuid)    to authenticated;
