-- public.mark_approval_notification_delivery
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0063_approval_notification_delivery.sql.
-- True-latest definition taken from 0063_approval_notification_delivery.sql.

create or replace function public.mark_approval_notification_delivery(
    p_delivery_id uuid,
    p_state       text,
    p_error       text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_state text;
begin
    if p_state not in ('sent', 'failed', 'pending') then
        raise exception 'mark_approval_notification_delivery: unsupported state %', p_state;
    end if;

    update public.approval_notification_delivery
       set state = case
               when p_state = 'pending' and attempt_count >= 5 then 'failed'
               else p_state
           end,
           sent_at = case when p_state = 'sent' then now() else sent_at end,
           locked_at = null,
           last_error = case when p_state = 'sent' then null else nullif(p_error, '') end,
           available_at = case
               when p_state = 'pending' and attempt_count < 5 then
                   now() + (least(60, 5 * greatest(attempt_count, 1)) * interval '1 minute')
               else available_at
           end,
           updated_at = now()
     where id = p_delivery_id
       and state = 'sending'
     returning state into v_state;

    return v_state;
end;
$$;

comment on function public.mark_approval_notification_delivery(uuid, text, text) is
    'Service-role RPC for the APNs sender to mark a claimed approval notification sent, failed, or pending for bounded retry, returning the final outbox state. Pending retries back off by attempt count and fail after five attempts.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.mark_approval_notification_delivery(uuid, text, text) from public, anon, authenticated;
grant execute on function public.mark_approval_notification_delivery(uuid, text, text) to service_role;
