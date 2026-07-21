-- public.update_event_window
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0035_update_event_window.sql.
-- True-latest definition taken from 0035_update_event_window.sql.

-- 0035_update_event_window.sql
--
-- update_event_window — make BOTH ends of an event premises' window editable
-- (issue #438). Implements docs/data-model.md §7.6.
--
-- THE GAP. Migration 0008 shipped extend_event(premises_id, new_end_at), which
-- moves only the END of an event window; the START was fixed at create
-- (add_event_premises) and had no mutator. The Places UI therefore showed the
-- start read-only after creation. #438 asks for both the start and the end to be
-- editable on an existing event. This RPC is the missing two-ended mutator:
-- extend_event stays (a narrower, end-only convenience the editor's debounced
-- end-scrub still uses); update_event_window is the full-window edit.
--
-- AUTH + INVARIANTS (mirrors extend_event exactly).
--   * Admin-gated: the caller must be is_admin of the premises' Click.
--   * Event-kind only: a permanent premises has no window; rewriting it would
--     violate the 0003 CHECK (permanent ⇒ start_at/end_at NULL). We raise rather
--     than silently no-op (CLAUDE.md "no silent fallbacks").
--   * end_at strictly after start_at (the same invariant add_event_premises and
--     the 0003 CHECK enforce), so the window can never invert or be zero-length.
-- SECURITY DEFINER, empty search_path, schema-qualified; EXECUTE to authenticated
-- only. Re-notify (the moved window) is a 2c concern, deferred like extend_event.

-- ---------------------------------------------------------------------------
-- update_event_window(premises_id, starts_at, ends_at)
--   Rewrites BOTH ends of an event premises' window. Admin-gated; event-kind
--   only; ends_at must be strictly after starts_at.
-- ---------------------------------------------------------------------------
create or replace function public.update_event_window(
    p_event_id  uuid,
    p_starts_at timestamptz,
    p_ends_at   timestamptz
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id uuid;
    v_kind     public.premises_kind;
begin
    select click_id, kind into v_click_id, v_kind
      from public.premises where id = p_event_id;
    if v_click_id is null then
        raise exception 'update_event_window: premises % not found', p_event_id;
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'update_event_window: caller is not an admin of the premises'' Click';
    end if;
    if v_kind <> 'event' then
        raise exception 'update_event_window: premises % is not an event premises', p_event_id;
    end if;
    if p_starts_at is null or p_ends_at is null then
        raise exception 'update_event_window: both starts_at and ends_at are required';
    end if;
    if p_ends_at <= p_starts_at then
        raise exception 'update_event_window: ends_at must be after starts_at';
    end if;

    update public.premises
       set start_at = p_starts_at,
           end_at   = p_ends_at
     where id = p_event_id;
    -- Re-notify (moved window) via 2c.
end;
$$;

comment on function public.update_event_window(uuid, timestamptz, timestamptz) is
    'data-model.md §7.6 — rewrites both ends of an event premises window (is_admin-gated; event-kind only; end>start); re-notify deferred to 2c.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.update_event_window(uuid, timestamptz, timestamptz) from public, anon;
grant  execute on function public.update_event_window(uuid, timestamptz, timestamptz) to authenticated;
