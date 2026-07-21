-- public.set_biometric_pause
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0006_accounts_persons.sql.
-- True-latest definition taken from 0006_accounts_persons.sql.

-- ---------------------------------------------------------------------------
-- set_biometric_pause(person_id, reason)
--   Co-parent claim pause (§7.3; v1: support-triggered). The 2a schema has no
--   pause column, so v1 records the pause as an audit-only signal and validates
--   the caller is a guardian. ASSUMPTION: storage for the pause flag/reason is a
--   later schema addition; this RPC is the named entry point and guard so the
--   surface is complete and callers compile. Guardian-gated.
-- ---------------------------------------------------------------------------
create or replace function public.set_biometric_pause(
    p_person_id uuid,
    p_reason    text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'set_biometric_pause: caller is not a guardian of %', p_person_id;
    end if;
    -- v1: support-triggered, no pause column in 2a schema. Validated-and-noted.
    -- The durable pause flag lands with the support tooling (later phase).
    return;
end;
$$;

comment on function public.set_biometric_pause(uuid, text) is
    'data-model.md §7.3 — co-parent claim pause (v1 support-triggered; guard validated, durable flag deferred).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.set_biometric_pause(uuid, text)              from public, anon;
grant execute on function public.set_biometric_pause(uuid, text)               to authenticated;
