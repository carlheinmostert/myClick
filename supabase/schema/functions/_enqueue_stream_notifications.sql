-- public._enqueue_stream_notifications
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0065_stream_notification_delivery.sql.
-- True-latest definition taken from 0065_stream_notification_delivery.sql.

create or replace function public._enqueue_stream_notifications(p_blob_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_blob            public.stream_blob%rowtype;
    v_recent_count    integer;
    v_count           integer := 0;
begin
    select * into v_blob
      from public.stream_blob sb
     where sb.id = p_blob_id;

    if v_blob.id is null then
        raise exception '_enqueue_stream_notifications: blob % not found', p_blob_id;
    end if;

    if v_blob.state <> 'live' then
        return 0;
    end if;

    select greatest(count(*)::integer, 1) into v_recent_count
      from public.stream_blob sb
     where sb.click_id = v_blob.click_id
       and sb.state = 'live'
       and sb.uploaded_at >= now() - interval '5 minutes';

    insert into public.stream_notification_delivery (
        push_token_id,
        target_account_id,
        blob_id,
        click_id,
        group_key_version_id,
        storage_path,
        wrapped_blob_key_b64,
        recent_count
    )
    select pt.id,
           m.account_id,
           v_blob.id,
           v_blob.click_id,
           v_blob.group_key_version_id,
           v_blob.storage_path,
           encode(v_blob.wrapped_blob_key, 'base64'),
           v_recent_count
      from public.membership m
      join public.push_token pt on pt.account_id = m.account_id
     where m.click_id = v_blob.click_id
       and m.state = 'active'
       and m.receive_scope <> 'off'
       and m.stream_notifications_enabled
       and m.account_id <> v_blob.uploaded_by
       and public._stream_notification_recipient_eligible(m.account_id, p_blob_id)
    on conflict (push_token_id, blob_id)
        where state in ('pending', 'sending')
    do update set
        recent_count = excluded.recent_count,
        available_at = now(),
        updated_at = now(),
        last_error = null;

    get diagnostics v_count = row_count;
    return v_count;
end;
$$;

comment on function public._enqueue_stream_notifications(uuid) is
    'Internal helper: enqueues content-light Stream poke deliveries for eligible recipients with registered push tokens. Eligibility delegates to _stream_notification_recipient_eligible (entitlement, membership, and the full _stream_blob_deliverable_to delivery gate).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public._enqueue_stream_notifications(uuid) from public, anon, authenticated;
