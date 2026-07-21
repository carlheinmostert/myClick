-- public.request_capture
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0058_capture_request_and_approve.sql, 0063_approval_notification_delivery.sql.
-- True-latest definition taken from 0063_approval_notification_delivery.sql.

-- request_capture override: enqueue photographer/capturer request pushes only
-- when the state actually transitions to requested.
create or replace function public.request_capture(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'request_capture: no authenticated principal';
    end if;
    if not public.is_member(p_click_id) then
        raise exception 'request_capture: caller is not an active member of %', p_click_id;
    end if;

    update public.membership
       set capture_request_state = 'requested'
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active'
       and capture_request_state in ('none', 'declined');

    if found then
        perform public._enqueue_approval_notification_for_admins(
            p_click_id,
            'capture-request',
            v_account_id
        );
    end if;
end;
$$;

comment on function public.request_capture(uuid) is
    'data-model.md §7.4 / ADR-0025 — the MEMBER asks to become a photographer in a Click; on a new outstanding request, enqueues content-light capture-request APNs notifications for active admins with registered push tokens.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.request_capture(uuid)                        from public, anon;
grant  execute on function public.request_capture(uuid)                         to authenticated;
revoke execute on function public.request_capture(uuid) from public, anon;
grant execute on function public.request_capture(uuid) to authenticated;
