-- public.revoke_licence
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
-- revoke_licence(licence_id)
--   Revokes a seat (§7.8). Owner-gated. Unassigns (assignee_id := null). The
--   seat remains owned and re-assignable. Idempotent.
--
--   ADR-0055: a seat can now fund a RECEIVE ENTITLEMENT, so freeing it must free
--   that too. Without this, revoke-then-re-sponsor lets ONE billed seat back an
--   unlimited number of live entitlements — there is no trigger on public.licence
--   and _stream_entitlement_admits gates on status alone. The helper is a no-op
--   for a personal seat or a photographer seat, so nothing else changes.
--
--   The row is locked in the same statement that reads assignee_id (lock order:
--   LICENCE, then STREAM_ENTITLEMENT inside the helper), so the account handed to
--   the helper is the one this call actually displaced rather than one a concurrent
--   transfer has already moved. The UPDATE below takes that same row lock anyway;
--   `for update` only moves it earlier, closing the read-then-write window.
--
--   Revoking a STREAMING seat stays allowed, deliberately, where assigning one
--   through this family does not: freeing a seat is not handing one out, and it is
--   the path the entitlement follows back down.
-- ---------------------------------------------------------------------------
create or replace function public.revoke_licence(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_previous uuid;
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'revoke_licence: caller does not own licence %', p_licence_id;
    end if;

    select l.assignee_id into v_previous
      from public.licence l
     where l.id = p_licence_id
       for update;

    update public.licence set assignee_id = null where id = p_licence_id;

    perform public._release_sponsored_receive(p_licence_id, v_previous);
end;
$$;

comment on function public.revoke_licence(uuid) is
    'data-model.md §7.8 / ADR-0055 — revokes (unassigns) a licence seat (is_licence_owner-gated; idempotent). Locks the seat row before reading its assignee. A sponsored receive entitlement riding on the seat is released with it.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.revoke_licence(uuid)           from public, anon;
grant execute on function public.revoke_licence(uuid)            to authenticated;
