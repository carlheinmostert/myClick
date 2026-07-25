-- public._enqueue_approval_notification_for_admins
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0063_approval_notification_delivery.sql, 0066_member_request_inviter_notifications.sql.
-- True-latest definition taken from 0066_member_request_inviter_notifications.sql.

create or replace function public._enqueue_approval_notification_for_admins(
    p_click_id          uuid,
    p_kind              text,
    p_request_id        uuid default null,
    p_also_account_id   uuid default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count integer := 0;
begin
    if p_kind not in ('member-request', 'capture-request') then
        raise exception '_enqueue_approval_notification_for_admins: unsupported kind %', p_kind;
    end if;

    insert into public.approval_notification_delivery (
        push_token_id,
        target_account_id,
        kind,
        click_id,
        request_id
    )
    select pt.id,
           recipients.account_id,
           p_kind,
           p_click_id,
           p_request_id
      from (
        select m.account_id
          from public.membership m
         where m.click_id = p_click_id
           and m.state = 'active'
           and m.is_admin = true
        union
        select p_also_account_id
         where p_also_account_id is not null
           and exists (
               select 1
                 from public.membership m2
                where m2.click_id = p_click_id
                  and m2.account_id = p_also_account_id
                  and m2.state = 'active'
           )
      ) recipients
      join public.push_token pt on pt.account_id = recipients.account_id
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

comment on function public._enqueue_approval_notification_for_admins(uuid, text, uuid, uuid) is
    'Internal helper: enqueues content-light APNs approval notifications for active admins with registered push tokens, plus an optional extra active member (e.g. the invite creator on join_click). Payload route only: kind, click_id, optional opaque request_id.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- The 3-arg signature was dropped by 0066 — do not revoke it here (REVOKE has no IF EXISTS and
-- aborts a canonical re-apply on any post-0066 database).
revoke execute on function public._enqueue_approval_notification_for_admins(uuid, text, uuid, uuid) from public, anon, authenticated;
