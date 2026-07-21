-- public.add_event_premises
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0008_premises.sql.
-- True-latest definition taken from 0008_premises.sql.

-- ---------------------------------------------------------------------------
-- add_event_premises(click_id, label, polygon, start_at, end_at, notify_copy)
--   Adds an EVENT premises; fires parent notifications (§7.6). Admin-gated. The
--   0003 CHECK enforces end_at > start_at. The parent notification (notify_copy)
--   is dispatched by the 2c notification layer; recorded here as the data change.
-- ---------------------------------------------------------------------------
create or replace function public.add_event_premises(
    p_click_id    uuid,
    p_label       text,
    p_polygon     jsonb,
    p_start_at    timestamptz,
    p_end_at      timestamptz,
    p_notify_copy text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_premises_id uuid;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'add_event_premises: caller is not an admin of %', p_click_id;
    end if;
    if p_label is null or length(trim(p_label)) = 0 then
        raise exception 'add_event_premises: label must be non-empty';
    end if;
    if p_polygon is null then
        raise exception 'add_event_premises: polygon must not be null';
    end if;
    if p_start_at is null or p_end_at is null then
        raise exception 'add_event_premises: event window (start_at, end_at) is required';
    end if;
    if p_end_at <= p_start_at then
        raise exception 'add_event_premises: end_at must be after start_at';
    end if;

    insert into public.premises (click_id, kind, label, polygon, start_at, end_at)
    values (p_click_id, 'event', p_label, p_polygon, p_start_at, p_end_at)
    returning id into v_premises_id;

    -- Parent notification (p_notify_copy) is dispatched by the 2c notification
    -- layer (APNs via edge function). No-op here beyond the data change.
    return v_premises_id;
end;
$$;

comment on function public.add_event_premises(uuid, text, jsonb, timestamptz, timestamptz, text) is
    'data-model.md §7.6 — adds an event premises with a window; parent notify deferred to 2c. is_admin-gated.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.add_event_premises(uuid, text, jsonb, timestamptz, timestamptz, text)    from public, anon;
grant execute on function public.add_event_premises(uuid, text, jsonb, timestamptz, timestamptz, text)     to authenticated;
