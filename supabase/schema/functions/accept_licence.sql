-- public.accept_licence
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0010_licences_billing.sql.
-- True-latest definition taken from 0010_licences_billing.sql.

-- ---------------------------------------------------------------------------
-- accept_licence(licence_id)  [2]
--   Accepts an assigned seat (§7.8; bundled with accept_capture). Assignee-
--   gated: the caller must be the licence's assignee. v1 acceptance is the
--   assignee confirming the assignment; the assignment is already recorded, so
--   acceptance is a validated, idempotent acknowledgement. (No separate
--   "accepted" column in 2a; assignment + assignee-confirmation is the contract.)
--
-- ---------------------------------------------------------------------------
-- A41: IT WRITES AN AUDIT ROW, AND IT IS THE ONLY RECORD THIS ACT LEAVES
-- ---------------------------------------------------------------------------
-- Since 0010 this function has recorded NOTHING. It has no "accepted" column to write —
-- the assignee's confirmation IS the whole event — so with no audit row, a seat being
-- accepted left no trace anywhere in the database. That is the one act in the licence
-- family where the audit row is not corroboration of a state change; it is the state
-- change's only evidence.
--
-- It went unwritten because there was no log with a shape that fitted it. audit_log was
-- keyed on a Click and this seat may belong to none; organisation_audit_log was keyed on
-- a NOT NULL organisation and this seat may belong to none of those either — the person
-- who bought a licence on Apple and joined nothing is exactly Carl's case for one log.
-- A41 gives the row somewhere to go.
--
-- AUDIENCE 'operator', ORGANISATION NULL, and both deliberately. This is the generic
-- licence family (§7.8), reachable for a personal Apple seat and an Organisation seat
-- alike, and naming an Organisation here would put a second, differently-worded record of
-- the same act in front of a Seat-Admin who is already shown organisation.licence_set by
-- the console's own control. One event, one row a school reads, and this is not it.
-- ---------------------------------------------------------------------------
create or replace function public.accept_licence(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_assignee(p_licence_id) then
        raise exception 'accept_licence: caller is not the assignee of %', p_licence_id;
    end if;
    -- Assignee confirms. Idempotent on state — there is none to change — and therefore
    -- NOT idempotent on the log: a second acceptance appends a second row, because two
    -- confirmations are two events and an append-only log that swallowed the repeat would
    -- be asserting the person only pressed once.
    perform public._audit_append(
        null, 'licence.accepted', 'licence', p_licence_id, '{}'::jsonb,
        p_audience => 'operator'
    );
end;
$$;

comment on function public.accept_licence(uuid) is
    'data-model.md §7.8 [2] / A41 — assignee accepts an assigned seat (is_assignee-gated). Idempotent on state because there is no state to change: the confirmation IS the event, which is why the audit row it has written since A41 is the only evidence the act leaves anywhere. Audience operator, no Organisation named: this is the generic licence family and a school already reads organisation.licence_set for the same seat.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.accept_licence(uuid)           from public, anon;
grant execute on function public.accept_licence(uuid)            to authenticated;
