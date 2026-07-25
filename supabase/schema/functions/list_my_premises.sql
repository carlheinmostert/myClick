-- public.list_my_premises
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0021_list_my_premises.sql.
-- True-latest definition taken from 0021_list_my_premises.sql.

-- 0021_list_my_premises.sql
--
-- Implements docs/data-model.md §7.6 (Family 5 — Premises): the MISSING read.
--
-- Premises had writes only (add_premises / add_event_premises / extend_event /
-- update_premises / delete_premises, migration 0008) and no read. The client
-- could not discover a Click's polygons, so the on-device premises-scoped
-- recognition union (the automatic recognition model, PROTOCOL.md §7.1/§7.9)
-- had no way to evaluate scope. This adds that read.
--
-- list_my_premises() returns every premises row of every Click the CALLER is a
-- member of (active OR pending), gated by the membership join — the same gate
-- list_my_clicks (0016) uses. It does NOT filter by can_capture server-side:
-- the client already lists its memberships (list_my_clicks) and filters the
-- premises by the can_capture+active Clicks on-device (one round-trip, the
-- server stays dumb). Returns PLAINTEXT polygons (v1; premises-encryption is a
-- v2 item, PROTOCOL.md §5.5 / data-model.md §5.1).
--
-- Point-in-polygon evaluation runs ON-DEVICE; there is no server-side geo
-- engine (data-model.md §5.1). The device location NEVER reaches the server —
-- the server hands out the polygons and learns nothing about where the device
-- is (PROTOCOL.md §7.9). An `event` premises carries its start_at/end_at window;
-- the on-device evaluator honours it (the server returns the row regardless of
-- the window — "is now inside the window" is the device's call, like every
-- other geo decision).
--
-- Conventions (§7.1): SECURITY DEFINER, empty search_path, schema-qualified,
-- EXECUTE granted to authenticated only (revoked from public + anon). A read,
-- so `stable`. Additive + idempotent (create or replace), so re-applying over a
-- staging branch is a no-op.

-- ---------------------------------------------------------------------------
-- list_my_premises()
--   Returns the premises rows of every Click the caller is a member of (active
--   or pending). The membership join is the gate. Plaintext polygons (v1). The
--   client filters by its can_capture+active memberships (list_my_clicks) and
--   evaluates point-in-polygon + the event window ON-DEVICE.
-- ---------------------------------------------------------------------------
create or replace function public.list_my_premises()
returns table (
    id        uuid,
    click_id  uuid,
    kind      public.premises_kind,
    label     text,
    polygon   jsonb,
    start_at  timestamptz,
    end_at    timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    select p.id,
           p.click_id,
           p.kind,
           p.label,
           p.polygon,
           p.start_at,
           p.end_at
      from public.premises p
      join public.membership m on m.click_id = p.click_id
     where m.account_id = auth.uid()
       and m.state in ('active', 'pending')
     order by p.click_id, p.created_at;
$$;

comment on function public.list_my_premises() is
    'data-model.md §7.6 — lists every premises of the caller''s Clicks (active+pending memberships); plaintext polygons (v1). The MISSING read that lets the client evaluate the premises-scoped recognition union on-device (PROTOCOL.md §7.9). The client filters by can_capture; point-in-polygon + the event window are device-side.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.list_my_premises() from public, anon;
grant  execute on function public.list_my_premises() to authenticated;
