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
        update public.licence
           set assignee_id = p_account_id
         where id = p_licence_offer;
    end if;

    -- Proposal intent recorded; accept_capture flips can_capture after the
    -- licence rule check. (No durable pending-capture column in 2a.)
    return;
end;
$$;

comment on function public.propose_capture(uuid, uuid, uuid) is
    'data-model.md §7.4 [2] — proposes the photographer role (billing moment); optionally assigns a licence seat. is_admin-gated.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.propose_capture(uuid, uuid, uuid)            from public, anon;
grant execute on function public.propose_capture(uuid, uuid, uuid)             to authenticated;
