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

-- ---------------------------------------------------------------------------
-- event_exclude_person(premises_id, person_id)
--   Per-child event opt-out (§7.5/§5.2). ENFORCES the deferred rule: an
--   exclusion may reference ONLY an event-kind premises. Guardian-gated (you
--   exclude your own child). Idempotent on (premises, person).
-- ---------------------------------------------------------------------------
create or replace function public.event_exclude_person(
    p_premises_id uuid,
    p_person_id   uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_kind public.premises_kind;
begin
    -- Guardian self-protection: you may only exclude a child you guard.
    if not public.is_guardian(p_person_id) then
        raise exception 'event_exclude_person: caller is not a guardian of %', p_person_id;
    end if;

    select kind into v_kind from public.premises where id = p_premises_id;
    if v_kind is null then
        raise exception 'event_exclude_person: premises % not found', p_premises_id;
    end if;

    -- THE DEFERRED RULE (§5.2): exclusion only references an event-kind premises.
    if v_kind <> 'event' then
        raise exception 'event_exclude_person: premises % is not an event premises; exclusions apply to events only', p_premises_id;
    end if;

    insert into public.event_exclusion (premises_id, person_id)
    values (p_premises_id, p_person_id)
    on conflict (premises_id, person_id) do nothing;
end;
$$;

comment on function public.event_exclude_person(uuid, uuid) is
    'data-model.md §7.5/§5.2 — per-child event opt-out; ENFORCES event-kind-only rule. is_guardian-gated.';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.add_premises(uuid, text, jsonb)                                          from public, anon;
revoke execute on function public.add_event_premises(uuid, text, jsonb, timestamptz, timestamptz, text)    from public, anon;
revoke execute on function public.extend_event(uuid, timestamptz)                                          from public, anon;
revoke execute on function public.update_premises(uuid, text, jsonb)                                       from public, anon;
revoke execute on function public.delete_premises(uuid)                                                    from public, anon;
revoke execute on function public.event_exclude_person(uuid, uuid)                                         from public, anon;

grant execute on function public.add_premises(uuid, text, jsonb)                                           to authenticated;
grant execute on function public.add_event_premises(uuid, text, jsonb, timestamptz, timestamptz, text)     to authenticated;
grant execute on function public.extend_event(uuid, timestamptz)                                           to authenticated;
grant execute on function public.update_premises(uuid, text, jsonb)                                        to authenticated;
grant execute on function public.delete_premises(uuid)                                                     to authenticated;
grant execute on function public.event_exclude_person(uuid, uuid)                                          to authenticated;
