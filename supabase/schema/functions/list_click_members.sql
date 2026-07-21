-- public.list_click_members
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 4 time(s) across 0027_member_display_names.sql, 0052_streaming_click_settings.sql, 0058_capture_request_and_approve.sql, 0065_stream_notification_delivery.sql.
-- True-latest definition taken from 0065_stream_notification_delivery.sql.

create or replace function public.list_click_members(p_click_id uuid)
returns table (
    account_id                   uuid,
    is_admin                     boolean,
    can_capture                  boolean,
    member_name_ciphertext       text,     -- base64 of the sealed member name, or NULL if not set
    member_name_version          integer,
    receive_scope                public.receive_scope,
    capture_request_state        text,     -- none | requested | approved | declined (ADR-0025)
    stream_notifications_enabled boolean   -- (0065) per-member APNs poke preference
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id,
           m.is_admin,
           m.can_capture,
           encode(m.member_name_ciphertext, 'base64') as member_name_ciphertext,
           m.member_name_version,
           m.receive_scope,
           m.capture_request_state,
           m.stream_notifications_enabled
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'active'
      and public.is_member(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_click_members(uuid) is
    'data-model.md §7.4 / §9.6 / ADR-0025 — lists a Click''s ACTIVE members (account_id, is_admin, can_capture, receive_scope, capture_request_state, stream_notifications_enabled) with the member name as BASE64 CIPHERTEXT (sealed under the group key, migration 0027; decrypted client-side by a co-member) + member_name_version. capture_request_state (none|requested|approved|declined) exposes the photographer request-and-approve status. stream_notifications_enabled (0065) is the member''s own APNs poke preference for Stream publishes. is_member-gated inside the query: a non-member gets an empty result.';
