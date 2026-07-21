-- public.list_live_activity_tokens_for_recipient
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0068_live_activity_push_tokens.sql, 0071_live_activity_token_burst_hygiene.sql, 0090_restore_live_activity_token_burst_hygiene.sql.
-- True-latest definition taken from 0090_restore_live_activity_token_burst_hygiene.sql.

-- ---------------------------------------------------------------------------
-- 3 of 3 -- list_live_activity_tokens_for_recipient
-- ---------------------------------------------------------------------------
-- Restores the trailing ORDER BY that 0068 removed -- 0068's version terminates
-- the WHERE clause with `);` and returns rows unordered. Update tokens come back
-- newest-first by last_seen_at so the dispatcher reaches the live activity, not
-- whichever row the sequential scan happened to surface first. The
-- `case when ... = 'update'` wrapper confines the recency ordering to update
-- tokens; push_to_start rows have no meaningful recency here and sort by role.
create or replace function public.list_live_activity_tokens_for_recipient(
    p_account_id uuid,
    p_click_id   uuid,
    p_token_role text default null
)
returns table (
    token_hex   text,
    environment text,
    bundle_id   text,
    token_role  text,
    click_id    uuid,
    activity_id text
)
language sql
stable
security definer
set search_path = ''
as $$
    select lat.token_hex,
           lat.environment,
           lat.bundle_id,
           lat.token_role,
           lat.click_id,
           lat.activity_id
      from public.live_activity_push_token lat
     where lat.account_id = p_account_id
       and (p_token_role is null or lat.token_role = p_token_role)
       and (
            lat.token_role = 'push_to_start'
            or (lat.token_role = 'update' and lat.click_id = p_click_id)
       )
     order by
           case when lat.token_role = 'update' then lat.last_seen_at end desc nulls last,
           lat.token_role;
$$;

comment on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) is
    'Service-role helper: ActivityKit tokens for one recipient + Click, update tokens newest-first. Used by send-stream-notifications.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) to service_role;
-- Service-role only: reads another account's routing tokens, so `authenticated`
-- is revoked here as well as public and anon.
revoke execute on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) from public, anon, authenticated;
grant  execute on function public.list_live_activity_tokens_for_recipient(uuid, uuid, text) to service_role;
