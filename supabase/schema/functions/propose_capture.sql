-- public.propose_capture
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0007_clicks_membership_optin.sql.
-- True-latest definition taken from 0007_clicks_membership_optin.sql.

-- ---------------------------------------------------------------------------
-- propose_capture(click_id, account_id, licence_offer?)  [2]
--   Proposes the photographer role — the billing moment (§7.4). Admin-gated.
--   If a licence is offered, it is assigned to the target (the assign half of
--   the bundle). The proposal does NOT flip can_capture on; accept_capture does,
--   and only after the licence rule is satisfied. v1 records the proposal as a
--   validated precondition (no pending-capture column in 2a) plus the optional
--   licence assignment. The target must be a member of the Click.
--
--   ADR-0055 adds two things to the bundled assignment, and nothing else here
--   changes.
--
--   1. A STREAMING SEAT CANNOT BE OFFERED AS A CAPTURE LICENCE. Before the
--      product axis existed every paid seat was a capture seat, so there was
--      nothing to check. Now there is: offering a receive-only R49 seat as the
--      licence half of a photographer proposal is meaningless — accept_capture
--      would refuse it anyway once _licence_applies_to_click requires
--      product = 'photographer' — and silently assigning it burns a seat the
--      organisation is paying to give a parent. Fail loud instead.
--
--   2. THE ENTITLEMENT FOLLOWS THE SEAT. This is one of the six paths that
--      re-point licence.assignee_id, and it was the one most easily missed: it
--      does not look like a seat function, and the assignment is a three-line side
--      effect of an offer. Its only seat gate is is_licence_owner, which ADR-0055
--      widens to admit organisation admins. So it locks the offered seat, captures
--      the previous assignee and calls the shared release helper when the assignee
--      actually changes, exactly as assign_licence and transfer_licence do.
--
--      With guard 1 in place the helper is a no-op on every offer this function
--      can now accept — it returns 0 for a photographer seat. That is deliberate
--      defence in depth, not dead weight: it is what keeps this path correct if
--      a third product is ever added, or if guard 1 is ever loosened, and it is
--      what stops the function drifting away from the other five re-point
--      writers. It also has a live consequence today, in the negative: re-pointing a
--      staffer's PHOTOGRAPHER seat must NOT lapse a sponsored receive
--      entitlement that a DIFFERENT seat is funding, and routing through the
--      helper — which reads the seat's own product — is what guarantees that.
-- ---------------------------------------------------------------------------
create or replace function public.propose_capture(
    p_click_id   uuid,
    p_account_id uuid,
    p_licence_offer uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_product  public.licence_product;
    v_previous uuid;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'propose_capture: caller is not an admin of %', p_click_id;
    end if;
    if not exists (
        select 1 from public.membership m
        where m.click_id = p_click_id and m.account_id = p_account_id
          and m.state in ('pending', 'active')
    ) then
        raise exception 'propose_capture: target % is not a member of %', p_account_id, p_click_id;
    end if;

    -- Optional bundled licence assignment (assign half). Owner-gated via the
    -- licence's owner; the proposing admin must own the offered seat.
    if p_licence_offer is not null then
        if not public.is_licence_owner(p_licence_offer) then
            raise exception 'propose_capture: caller does not own offered licence %', p_licence_offer;
        end if;

        -- Lock order: LICENCE, then STREAM_ENTITLEMENT inside the helper. The row
        -- is locked by the same statement that reads assignee_id, so the previous
        -- assignee handed to the helper is the one this offer actually displaced.
        select l.product, l.assignee_id
          into v_product, v_previous
          from public.licence l
         where l.id = p_licence_offer
           for update;

        if v_product = 'streaming' then
            raise exception 'propose_capture: offered licence % is a streaming seat and confers no capture right; offer a photographer seat', p_licence_offer;
        end if;

        update public.licence
           set assignee_id = p_account_id
         where id = p_licence_offer;

        if v_previous is distinct from p_account_id then
            perform public._release_sponsored_receive(p_licence_offer, v_previous);
        end if;
    end if;

    -- Proposal intent recorded; accept_capture flips can_capture after the
    -- licence rule check. (No durable pending-capture column in 2a.)
    return;
end;
$$;

comment on function public.propose_capture(uuid, uuid, uuid) is
    'data-model.md §7.4 [2] / ADR-0055 — proposes the photographer role (billing moment); optionally assigns a licence seat. is_admin-gated. Refuses a streaming seat as the offered licence, and releases the previous assignee''s sponsored receive entitlement when the bundled assign re-points the seat.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.propose_capture(uuid, uuid, uuid)            from public, anon;
grant execute on function public.propose_capture(uuid, uuid, uuid)             to authenticated;
