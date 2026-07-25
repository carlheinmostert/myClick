-- public.decline_guardianship_request
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0034_request_guardianship.sql.
-- True-latest definition taken from 0034_request_guardianship.sql.

-- ===========================================================================
-- 5. decline_guardianship_request — turn down a pending request
-- ===========================================================================
--
-- Callable by an existing guardian of the request's person (the canonical
-- guardian declines), OR by the requester themselves (withdrawing their own ask).
-- Completes the lifecycle so a stale/mistaken request can be cleared without
-- minting anything. Idempotent: no live request the caller may resolve -> no-op.
create or replace function public.decline_guardianship_request(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id   uuid := auth.uid();
    v_person_id    uuid;
    v_requester_id uuid;
    v_state        public.guardianship_request_state;
begin
    if v_account_id is null then
        raise exception 'decline_guardianship_request: no authenticated principal';
    end if;

    select gr.person_id, gr.requester_account_id, gr.state
      into v_person_id, v_requester_id, v_state
      from public.guardianship_request gr
     where gr.id = p_request_id
     for update;

    -- Not found -> idempotent no-op (nothing to decline).
    if v_person_id is null then
        return;
    end if;

    -- Only the requester themselves, or an existing guardian of the child, may
    -- decline. A stranger cannot probe/resolve a request over a child they neither
    -- requested nor guard.
    if v_account_id <> v_requester_id and not public.is_guardian(v_person_id) then
        raise exception 'decline_guardianship_request: caller may not resolve request %', p_request_id;
    end if;

    -- Only a live (pending) request transitions; already-resolved is a no-op
    -- (state-stamped, idempotent).
    update public.guardianship_request
       set state = 'declined', resolved_at = now(), resolved_by = v_account_id
     where id = p_request_id and state = 'pending';
end;
$$;

comment on function public.decline_guardianship_request(uuid) is
    'data-model.md §7.3 [2] / ADR-0015 §5 — an existing guardian declines a pending co-guardianship request, OR the requester withdraws their own. State-stamped, idempotent. Migration 0034.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.decline_guardianship_request(uuid)      from public, anon;
grant execute on function public.decline_guardianship_request(uuid)       to authenticated;
