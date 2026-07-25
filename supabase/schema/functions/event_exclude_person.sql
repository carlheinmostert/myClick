-- public.event_exclude_person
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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.event_exclude_person(uuid, uuid)                                         from public, anon;
grant execute on function public.event_exclude_person(uuid, uuid)                                          to authenticated;
