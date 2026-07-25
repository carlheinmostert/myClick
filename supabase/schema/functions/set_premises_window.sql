-- public.set_premises_window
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

-- ---------------------------------------------------------------------------
-- set_premises_window(premises_id, starts_at, ends_at)
--   UNIFIES "a place" and "an event" for the UI: a single place row can be made
--   PERMANENT (always recognises) or TIME-LIMITED (an event window) without the
--   UI presenting two separate entities. This RPC flips a premises between the
--   two kinds in one admin-gated, atomic statement:
--     * starts_at/ends_at NON-NULL ⇒ make it an EVENT (kind='event', window set;
--       end>start re-validated, same as add_event_premises);
--     * both NULL ⇒ make it PERMANENT (kind='permanent', window cleared).
--   It respects the 0003 CHECK (event ⇒ window present; permanent ⇒ window NULL)
--   by setting kind and window together. Admin-gated like every premises mutator.
--   This is the missing structural piece behind the editor's "Time-limited"
--   toggle; without it the toggle could only choose the kind at create time.
-- ---------------------------------------------------------------------------
create or replace function public.set_premises_window(
    p_premises_id uuid,
    p_starts_at   timestamptz default null,
    p_ends_at     timestamptz default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id uuid;
begin
    select click_id into v_click_id from public.premises where id = p_premises_id;
    if v_click_id is null then
        raise exception 'set_premises_window: premises % not found', p_premises_id;
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'set_premises_window: caller is not an admin of the premises'' Click';
    end if;

    -- Exactly one of the two consistent shapes (the 0003 CHECK enforces the rest).
    if p_starts_at is null and p_ends_at is null then
        -- Make it permanent: clear the window.
        update public.premises
           set kind = 'permanent', start_at = null, end_at = null
         where id = p_premises_id;
    elsif p_starts_at is not null and p_ends_at is not null then
        if p_ends_at <= p_starts_at then
            raise exception 'set_premises_window: ends_at must be after starts_at';
        end if;
        -- Make it an event: set the window.
        update public.premises
           set kind = 'event', start_at = p_starts_at, end_at = p_ends_at
         where id = p_premises_id;
    else
        raise exception 'set_premises_window: pass BOTH starts_at and ends_at (an event), or NEITHER (permanent)';
    end if;
    -- Re-notify (kind/window change) via 2c.
end;
$$;

comment on function public.set_premises_window(uuid, timestamptz, timestamptz) is
    'data-model.md §7.6 — flips a premises between permanent and event (window set ⇒ event, NULL ⇒ permanent). Unifies place/event for the UI. is_admin-gated; end>start; re-notify deferred to 2c.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.set_premises_window(uuid, timestamptz, timestamptz) from public, anon;
grant  execute on function public.set_premises_window(uuid, timestamptz, timestamptz) to authenticated;
