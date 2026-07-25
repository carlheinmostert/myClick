-- public.update_premises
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
-- update_premises(premises_id, label, polygon)
--   Updates a premises; re-notifies (§7.6). Admin-gated. NULL = unchanged.
--   The event window is updated via extend_event, not here, to keep the 0003
--   window CHECK invariants in one place.
-- ---------------------------------------------------------------------------
create or replace function public.update_premises(
    p_premises_id uuid,
    p_label       text default null,
    p_polygon     jsonb default null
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
        raise exception 'update_premises: premises % not found', p_premises_id;
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'update_premises: caller is not an admin of the premises'' Click';
    end if;

    update public.premises
       set label   = coalesce(p_label, label),
           polygon = coalesce(p_polygon, polygon)
     where id = p_premises_id;
    -- Re-notify via 2c.
end;
$$;

comment on function public.update_premises(uuid, text, jsonb) is
    'data-model.md §7.6 — updates a premises label/polygon (is_admin-gated); re-notify deferred to 2c.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.update_premises(uuid, text, jsonb)                                       from public, anon;
grant execute on function public.update_premises(uuid, text, jsonb)                                        to authenticated;
