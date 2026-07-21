-- public._enqueue_approval_notification_for_account
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0064_request_outcome_notifications.sql.
-- True-latest definition taken from 0064_request_outcome_notifications.sql.

create or replace function public._enqueue_approval_notification_for_account(
    p_account_id uuid,
    p_kind       text,
    p_click_id   uuid,
    p_request_id uuid default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count integer := 0;
begin
    if p_kind not in (
        'member-request-approved',
        'member-request-rejected',
        'capture-request-approved',
        'capture-request-rejected'
    ) then
        raise exception '_enqueue_approval_notification_for_account: unsupported kind %', p_kind;
    end if;

    insert into public.approval_notification_delivery (
        push_token_id,
        target_account_id,
        kind,
        click_id,
        request_id
    )
    select pt.id,
           p_account_id,
           p_kind,
           p_click_id,
           p_request_id
      from public.push_token pt
     where pt.account_id = p_account_id
    on conflict (push_token_id, kind, click_id, coalesce(request_id, '00000000-0000-0000-0000-000000000000'::uuid))
        where state in ('pending', 'sending')
    do update set
        available_at = now(),
        updated_at = now(),
        last_error = null;

    get diagnostics v_count = row_count;
    return v_count;
end;
$$;

comment on function public._enqueue_approval_notification_for_account(uuid, text, uuid, uuid) is
    'Internal helper: enqueues content-light APNs request-outcome notifications for one account with registered push tokens. Payload route only: kind, click_id, optional opaque request_id.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public._enqueue_approval_notification_for_account(uuid, text, uuid, uuid) from public, anon, authenticated;
