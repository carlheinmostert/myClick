-- public.fetch_audit_log
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0011_approvals_audit.sql.
-- True-latest definition taken from 0011_approvals_audit.sql.

-- ---------------------------------------------------------------------------
-- fetch_audit_log(click_id, filters)
--   Returns the activity feed (§7.9). Admin-gated. filters is an optional jsonb
--   object; supported keys: { "action": text, "since": timestamptz, "limit": int }.
--   ASSUMPTION: §7.9 leaves the filter shape open; a small jsonb filter keeps the
--   signature stable while the UI's needs settle.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_audit_log(
    p_click_id uuid,
    p_filters  jsonb default '{}'::jsonb
)
returns table (
    id          uuid,
    actor_id    uuid,
    action      text,
    target_kind text,
    target_id   uuid,
    detail      jsonb,
    created_at  timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_action text   := p_filters ->> 'action';
    v_since  timestamptz := nullif(p_filters ->> 'since', '')::timestamptz;
    v_limit  integer := coalesce(nullif(p_filters ->> 'limit', '')::integer, 500);
begin
    if not public.is_admin(p_click_id) then
        raise exception 'fetch_audit_log: caller is not an admin of %', p_click_id;
    end if;

    return query
        select a.id, a.actor_id, a.action, a.target_kind, a.target_id, a.detail, a.created_at
          from public.audit_log a
         where a.click_id = p_click_id
           and (v_action is null or a.action = v_action)
           and (v_since  is null or a.created_at >= v_since)
         order by a.created_at desc
         limit v_limit;
end;
$$;

comment on function public.fetch_audit_log(uuid, jsonb) is
    'data-model.md §7.9 — returns a Click''s audit feed with optional filters (is_admin-gated).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.fetch_audit_log(uuid, jsonb)       from public, anon;
grant execute on function public.fetch_audit_log(uuid, jsonb)        to authenticated;
