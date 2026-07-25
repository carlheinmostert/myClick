-- public.delete_premises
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
-- delete_premises(premises_id)
--   Deletes a premises (§7.6). Admin-gated. Cascades to event_exclusion rows
--   by the FK in 0003.
-- ---------------------------------------------------------------------------
create or replace function public.delete_premises(p_premises_id uuid)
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
        return;  -- idempotent: already gone
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'delete_premises: caller is not an admin of the premises'' Click';
    end if;
    delete from public.premises where id = p_premises_id;
end;
$$;

comment on function public.delete_premises(uuid) is
    'data-model.md §7.6 — deletes a premises and its exclusions (is_admin-gated; idempotent).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.delete_premises(uuid)                                                    from public, anon;
grant execute on function public.delete_premises(uuid)                                                     to authenticated;
