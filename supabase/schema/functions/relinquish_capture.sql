-- public.relinquish_capture
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0083_self_capture_control.sql.
-- True-latest definition taken from 0083_self_capture_control.sql.

-- ===========================================================================
-- 2. relinquish_capture(click_id) — the MEMBER withdraws their OWN role. [is_member]
-- ===========================================================================
--
-- SELF-SCOPED and MEMBER-gated — deliberately NOT is_admin. No admin approves this and no admin can
-- block it; that is the whole point (see the header). The caller acts only on their own membership:
-- auth.uid() is the predicate, so there is no target-account parameter to abuse.
--
-- Resets capture_request_state to 'none', NOT 'declined'. The member was not turned down by anyone, and
-- 'none' is the state request_capture moves OUT OF (none/declined -> requested), so they can ask again
-- later without an admin first having to clear a state the member caused themselves. Matches what
-- revoke_capture (0065) resets to.
--
-- Idempotent: a member who is not currently a photographer matches no rows and this is a silent no-op —
-- a state-stamped move, not exception-driven control flow. Notifies nobody (matching revoke_capture;
-- there is no counterparty owed a push — the actor IS the subject). Does NOT remove the member from the
-- Click (leave_click is a separate act, and it DOES raise needs_rotation; this does not). No crypto in
-- SQL and no rotation — see the header.
create or replace function public.relinquish_capture(
    p_click_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'relinquish_capture: no authenticated principal';
    end if;
    if not public.is_member(p_click_id) then
        raise exception 'relinquish_capture: caller is not an active member of %', p_click_id;
    end if;

    -- State-stamped and self-scoped: the caller's OWN active membership only, and only while it
    -- actually holds the grant. Resets to 'none' because request_capture moves out of
    -- ('none', 'declined') — so the member can ask again with no admin having to clear anything.
    update public.membership
       set can_capture           = false,
           capture_request_state = 'none'
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active'
       and can_capture = true;
end;
$$;

comment on function public.relinquish_capture(uuid) is
    'data-model.md §7.4 / ADR-0025 §6 / PROTOCOL.md §6.2.1 — the MEMBER withdraws their OWN photographer grant: flips can_capture = false and resets capture_request_state -> none (not declined — they were not turned down, and none is what lets request_capture work again). SELF-SCOPED and is_member-gated, deliberately NOT is_admin: no admin approves it and no admin can block it, because a consent its subject cannot withdraw is not a consent (POPIA s.11(2)(b) / GDPR Art. 7(3)). Acts only on an active member who currently holds the grant; idempotent silent no-op otherwise. Notifies nobody. Does NOT remove the member (leave_click is separate). Distributes no key material and triggers NO group-key rotation — the relinquisher stays a member and legitimately keeps the group key. No crypto in SQL.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.relinquish_capture(uuid) from public, anon;
grant  execute on function public.relinquish_capture(uuid)  to authenticated;
