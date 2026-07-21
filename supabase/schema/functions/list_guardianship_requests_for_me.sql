-- public.list_guardianship_requests_for_me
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
-- 3. list_guardianship_requests_for_me — the canonical guardian's read
-- ===========================================================================
--
-- Returns the PENDING requests for any person the CURRENT account is a guardian
-- of (primary OR co). This is the missing notification/inbox channel: the
-- canonical guardian learns that someone wants to co-guardian their child, and
-- by whom (requester_account_id is needed to approve). A non-guardian sees
-- nothing — the requester never learns who the canonical guardian is because
-- there is no inverse read mapping person -> guardian for them.
create or replace function public.list_guardianship_requests_for_me()
returns table (
    request_id           uuid,
    person_id            uuid,
    click_id             uuid,
    requester_account_id uuid,
    created_at           timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    select gr.id,
           gr.person_id,
           gr.click_id,
           gr.requester_account_id,
           gr.created_at
    from public.guardianship_request gr
    where gr.state = 'pending'
      -- Only requests over a child the CALLER already guards. is_guardian is the
      -- exact gate that authorises acting on the canonical record (§8.2).
      and public.is_guardian(gr.person_id)
    order by gr.created_at asc;
$$;

comment on function public.list_guardianship_requests_for_me() is
    'data-model.md §7.3 [2] / ADR-0015 §5 — pending co-guardianship requests over a child the CALLER guards (the canonical guardian''s inbox). is_guardian-gated row-by-row; a non-guardian sees nothing. Migration 0034.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.list_guardianship_requests_for_me()     from public, anon;
grant execute on function public.list_guardianship_requests_for_me()      to authenticated;
