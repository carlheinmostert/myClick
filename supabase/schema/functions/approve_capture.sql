-- public.approve_capture
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0058_capture_request_and_approve.sql, 0064_request_outcome_notifications.sql.
-- True-latest definition taken from 0064_request_outcome_notifications.sql.

-- approve_capture: notify the requester when their photographer request is granted.
create or replace function public.approve_capture(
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
        raise exception 'approve_capture: caller is not an admin of %', p_click_id;
    end if;

    update public.membership
       set can_capture           = true,
           capture_request_state = 'approved'
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'active'
       and capture_request_state = 'requested';

    if found then
        perform public._enqueue_approval_notification_for_account(
            p_account_id,
            'capture-request-approved',
            p_click_id,
            p_account_id
        );
    end if;
end;
$$;

comment on function public.approve_capture(uuid, uuid) is
    'data-model.md §7.4 / ADR-0025 — an ADMIN grants the photographer role to a member who requested it. On approval, enqueues content-light capture-request-approved APNs to the requester.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.approve_capture(uuid, uuid)                  from public, anon;
grant  execute on function public.approve_capture(uuid, uuid)                   to authenticated;
