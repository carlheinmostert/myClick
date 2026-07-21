-- public.accept_guardianship_request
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
-- 4. accept_guardianship_request — REWRITE-equivalent of accept_guardian, but
--    consumed by the EXISTING guardian to grant the REQUESTER co-guardianship
-- ===========================================================================
--
-- Callable by an existing guardian of the request's person. Mints the
-- co-guardianship FOR THE NAMED REQUESTER (not the caller) using the SAME effect
-- as accept_guardian (insert into guardianship role 'co'), and consumes the
-- request. This is the two-sided-consent grant: the canonical guardian is the one
-- saying yes. No matching live request the caller may resolve -> raise (mint
-- nothing). Per ADR-0011, no new key scheme — co-guardianship rides the existing
-- distribution; the new co-guardian's device picks up the wraps it is now
-- entitled to exactly as today.
create or replace function public.accept_guardianship_request(p_request_id uuid)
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
        raise exception 'accept_guardianship_request: no authenticated principal';
    end if;

    -- Find and lock the request so a concurrent accept/decline cannot double-consume.
    select gr.person_id, gr.requester_account_id, gr.state
      into v_person_id, v_requester_id, v_state
      from public.guardianship_request gr
     where gr.id = p_request_id
     for update;

    if v_person_id is null then
        raise exception 'accept_guardianship_request: request % not found', p_request_id;
    end if;

    -- Only an EXISTING guardian of the child may approve. This is the consent gate:
    -- a non-guardian cannot grant co-guardianship over a child they do not guard.
    if not public.is_guardian(v_person_id) then
        raise exception 'accept_guardianship_request: caller is not a guardian of person %', v_person_id;
    end if;

    -- Idempotent re-accept: an already-resolved request is a no-op if it was
    -- accepted (the requester is, or was, granted). A declined request cannot be
    -- silently flipped to accepted (must be re-requested) — fail loud.
    if v_state = 'accepted' then
        return;
    elsif v_state = 'declined' then
        raise exception 'accept_guardianship_request: request % was declined; the requester must request again', p_request_id;
    end if;

    -- Mint the co-guardianship FOR THE REQUESTER. Same effect as accept_guardian
    -- (role 'co'); the (account, person) unique (0001) makes the insert safe and
    -- collapses an already-guardian requester to a no-op.
    insert into public.guardianship (account_id, person_id, role)
    values (v_requester_id, v_person_id, 'co')
    on conflict (account_id, person_id) do nothing;

    -- Consume the request (state-stamp; one accept per request).
    update public.guardianship_request
       set state = 'accepted', resolved_at = now(), resolved_by = v_account_id
     where id = p_request_id;
end;
$$;

comment on function public.accept_guardianship_request(uuid) is
    'data-model.md §7.3 [2] / ADR-0015 §5 — an EXISTING guardian approves a pending request, minting co-guardianship FOR THE NAMED REQUESTER (same effect as accept_guardian, role ''co'') and consuming the request. is_guardian-gated on the request''s person; no new key scheme (rides existing distribution, ADR-0011). Migration 0034.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.accept_guardianship_request(uuid)       from public, anon;
grant execute on function public.accept_guardianship_request(uuid)        to authenticated;
