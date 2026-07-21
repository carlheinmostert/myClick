-- public.extend_event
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
-- extend_event(premises_id, new_end_at)
--   Extends an event window; re-notifies (§7.6). Admin-gated (admin of the
--   premises' Click). Only valid for event-kind premises; the new end must be
--   after start. Idempotent if new_end_at equals the current end.
-- ---------------------------------------------------------------------------
create or replace function public.extend_event(
    p_premises_id uuid,
    p_new_end_at  timestamptz
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id uuid;
    v_kind     public.premises_kind;
    v_start_at timestamptz;
begin
    select click_id, kind, start_at into v_click_id, v_kind, v_start_at
      from public.premises where id = p_premises_id;
    if v_click_id is null then
        raise exception 'extend_event: premises % not found', p_premises_id;
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'extend_event: caller is not an admin of the premises'' Click';
    end if;
    if v_kind <> 'event' then
        raise exception 'extend_event: premises % is not an event premises', p_premises_id;
    end if;
    if p_new_end_at <= v_start_at then
        raise exception 'extend_event: new_end_at must be after start_at';
    end if;

    update public.premises set end_at = p_new_end_at where id = p_premises_id;
    -- Re-notify via 2c.
end;
$$;

comment on function public.extend_event(uuid, timestamptz) is
    'data-model.md §7.6 — extends an event premises window (is_admin-gated; event-kind only); re-notify deferred to 2c.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.extend_event(uuid, timestamptz)                                          from public, anon;
grant execute on function public.extend_event(uuid, timestamptz)                                           to authenticated;
