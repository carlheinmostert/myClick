-- public.revoke_capture
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0065_revoke_capture.sql.
-- True-latest definition taken from 0065_revoke_capture.sql.

-- ===========================================================================
-- revoke_capture(click_id, account_id) — an ADMIN removes the photographer role. [is_admin]
-- ===========================================================================
--
-- Admin-gated. Clears the TARGET member's can_capture and resets capture_request_state to 'none'
-- so they may request the role again. Acts only on an ACTIVE member who currently holds the grant
-- (can_capture = true). Idempotent: an already-non-photographer matches no rows and is a no-op.
-- Does NOT remove the member from the Click (remove_member is a separate act). Does NOT consult
-- the deferred billing licence (decoupled from billing, ADR-0025 / ADR-0012). No crypto in SQL.
create or replace function public.revoke_capture(
    p_click_id   uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'revoke_capture: caller is not an admin of %', p_click_id;
    end if;

    update public.membership
       set can_capture           = false,
           capture_request_state = 'none'
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'active'
       and can_capture = true;
end;
$$;

comment on function public.revoke_capture(uuid, uuid) is
    'data-model.md §7.4 / ADR-0025 — an ADMIN revokes an existing photographer grant: flips can_capture = false and resets capture_request_state -> none. is_admin-gated; acts only on an active member who currently holds the grant. Idempotent no-op otherwise. Does NOT remove the member (remove_member is separate). Decoupled from the deferred billing licence (migration 0007 / ADR-0012). No crypto in SQL.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.revoke_capture(uuid, uuid) from public, anon;
grant  execute on function public.revoke_capture(uuid, uuid)  to authenticated;
