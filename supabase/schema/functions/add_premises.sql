-- public.add_premises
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

-- 0008_premises.sql
--
-- Implements docs/data-model.md §7.6 (Family 5 — Premises).
--
-- Carries the second rule 2a deferred (NOTE in 0003): an EventExclusion may
-- reference only an EVENT-kind premises (§5.2). event_exclude_person enforces it.
--
-- Premises CRUD is is_admin-gated (§8.2). Notifications fired by add_event_
-- premises / extend_event / update_premises are a 2c concern (APNs via edge
-- functions); these RPCs perform the data change and leave a note where the
-- notification will hook in. SECURITY DEFINER, empty search_path, schema-
-- qualified; EXECUTE to authenticated only.

-- ---------------------------------------------------------------------------
-- add_premises(click_id, label, polygon)
--   Adds a PERMANENT premises (§7.6). Admin-gated. Permanent premises carry no
--   event window (the 0003 CHECK enforces start_at/end_at NULL for permanent).
-- ---------------------------------------------------------------------------
create or replace function public.add_premises(
    p_click_id uuid,
    p_label    text,
    p_polygon  jsonb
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
        raise exception 'add_premises: caller is not an admin of %', p_click_id;
    end if;
    if p_label is null or length(trim(p_label)) = 0 then
        raise exception 'add_premises: label must be non-empty';
    end if;
    if p_polygon is null then
        raise exception 'add_premises: polygon must not be null';
    end if;

    insert into public.premises (click_id, kind, label, polygon)
    values (p_click_id, 'permanent', p_label, p_polygon)
    returning id into v_premises_id;

    return v_premises_id;
end;
$$;

comment on function public.add_premises(uuid, text, jsonb) is
    'data-model.md §7.6 — adds a permanent premises to a Click (is_admin-gated).';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.add_premises(uuid, text, jsonb)                                          from public, anon;
grant execute on function public.add_premises(uuid, text, jsonb)                                           to authenticated;
