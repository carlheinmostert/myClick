-- public.request_guardianship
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
-- 2. request_guardianship — WRITES a durable pending request (member-gated)
-- ===========================================================================
--
-- Callable by an authenticated account that is an ACTIVE member of a Click into
-- which p_person_id is opted (the duplicate-detection scope of ADR-0015 §2.B).
-- The requester must NOT already guard the person (nothing to request) and must
-- not be a stranger to the Click (no cross-boundary leakage). Writes a pending
-- guardianship_request naming the (person, click, requester) triple. Returns the
-- request id. Reveals nothing about the canonical guardian's identity.
create or replace function public.request_guardianship(
    p_person_id uuid,
    p_click_id  uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_request_id uuid;
begin
    if v_account_id is null then
        raise exception 'request_guardianship: no authenticated principal';
    end if;
    if p_person_id is null or p_click_id is null then
        raise exception 'request_guardianship: person and click must not be null';
    end if;

    -- Click-scoped authorisation (the privacy line): the caller must be an ACTIVE
    -- member of the Click, AND the person must be opted into THAT Click. This is
    -- exactly the roster the caller's device is already entitled to decrypt
    -- (PROTOCOL §1.2/§1.3, §7.3) — so requesting leaks nothing the member could
    -- not already see, and it can never be raised across a Click boundary.
    if not public.is_member(p_click_id) then
        raise exception 'request_guardianship: caller is not an active member of click %', p_click_id;
    end if;
    if not exists (
        select 1 from public.optin o
        where o.person_id = p_person_id
          and o.click_id  = p_click_id
          and o.state in ('pending', 'approved')
    ) then
        -- The person is not (visibly) in this Click for this caller — refuse,
        -- rather than confirm/deny a child's presence outside the roster the
        -- caller already legitimately reads.
        raise exception 'request_guardianship: person % is not opted into click %', p_person_id, p_click_id;
    end if;

    -- If the caller ALREADY guards the person, there is nothing to request —
    -- idempotent no-op signalled by returning null (no live request needed).
    if public.is_guardian(p_person_id) then
        return null;
    end if;

    -- WRITE the pending request, naming the (person, click, requester) triple.
    -- Idempotent: a re-request for the same live pair refreshes the Click +
    -- created_at rather than stacking duplicates (the partial unique index guards
    -- "one live per pair").
    insert into public.guardianship_request (person_id, click_id, requester_account_id, state)
    values (p_person_id, p_click_id, v_account_id, 'pending')
    on conflict (person_id, requester_account_id) where (state = 'pending')
    do update set click_id   = excluded.click_id,
                  created_at = now()
    returning id into v_request_id;

    return v_request_id;
end;
$$;

comment on function public.request_guardianship(uuid, uuid) is
    'data-model.md §7.3 [2] / ADR-0015 §5 — a SECOND guardian (active member of a Click the child is opted into) REQUESTS co-guardianship of the already-enrolled child. Click-scoped (is_member + person opted into that Click); idempotent; reveals nothing about the canonical guardian. An existing guardian consumes it via accept_guardianship_request (two-sided consent). Migration 0034.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- 6. EXECUTE grants — authenticated only; revoke public + anon
-- ===========================================================================
revoke execute on function public.request_guardianship(uuid, uuid)        from public, anon;
grant execute on function public.request_guardianship(uuid, uuid)         to authenticated;
