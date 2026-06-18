-- 0003_premises.sql
--
-- Implements docs/data-model.md §5 (Premises, D2).
--
-- A premises is a geofence belonging to a Click; a Click has zero, one, or many.
-- Premises gate where a Click's recognition is active.
--
-- One table with a `kind` discriminator (§5.1):
--   - permanent — always active for the Click (e.g. school grounds).
--   - event     — bounded by startAt/endAt, auto-deactivates after endAt
--                 (e.g. an away sports day or a camp).
--
-- The polygon is stored as GeoJSON. Point-in-polygon runs ON-DEVICE; there is
-- NO server-side geo engine (no PostGIS) in v1 (§5.1). So the polygon is held
-- as jsonb, not geometry. Premises are server-visible plaintext in v1;
-- premises-encryption is a v2 item (PROTOCOL.md §5.5).
--
-- EventExclusion (§5.2): a Person-to-Premises join recording a per-child
-- opt-out of a single event premises. Default is opt-in; an exclusion row is
-- the exception.
--
-- Deny-all RLS is enabled on every table; no policies; no client grants.

-- ---------------------------------------------------------------------------
-- Enumerated types (§5.1)
-- ---------------------------------------------------------------------------
create type premises_kind as enum ('permanent', 'event');

-- ---------------------------------------------------------------------------
-- Premises (§5.1) — a Click geofence; permanent or event flavour.
-- ---------------------------------------------------------------------------
create table premises (
    id        uuid primary key default gen_random_uuid(),
    click_id  uuid not null references click (id) on delete cascade,
    kind      premises_kind not null,
    -- Human label (e.g. "school grounds", "away match @ Greenfield").
    label     text not null,
    -- GeoJSON polygon. jsonb (not PostGIS geometry) — point-in-polygon is
    -- evaluated on-device only (§5.1).
    polygon   jsonb not null,
    -- Event window. Required for kind = 'event', NULL for 'permanent'. The
    -- CHECK below enforces that, plus end-after-start ordering. An event
    -- auto-deactivates after end_at (§5.1) — evaluated at read time, not by
    -- a stored "active" flag.
    start_at  timestamptz,
    end_at    timestamptz,
    created_at timestamptz not null default now(),
    constraint premises_event_window_consistent check (
        (kind = 'event'     and start_at is not null and end_at is not null and end_at > start_at) or
        (kind = 'permanent' and start_at is null and end_at is null)
    )
);

create index premises_click_idx on premises (click_id);
-- Fast lookup of a Click's active event premises by window.
create index premises_event_window_idx on premises (click_id, end_at) where (kind = 'event');

comment on table premises is 'data-model.md §5.1 — a Click geofence (permanent or event); GeoJSON polygon, evaluated on-device.';
comment on column premises.polygon is 'GeoJSON polygon as jsonb; no server-side geo engine in v1 (data-model.md §5.1).';

-- ---------------------------------------------------------------------------
-- EventExclusion (§5.2) — per-child opt-out of a single event premises.
-- ---------------------------------------------------------------------------
create table event_exclusion (
    id          uuid primary key default gen_random_uuid(),
    premises_id uuid not null references premises (id) on delete cascade,
    person_id   uuid not null references person (id) on delete cascade,
    created_at  timestamptz not null default now(),
    -- A child is excluded from a given event premises at most once.
    constraint event_exclusion_premises_person_unique unique (premises_id, person_id)
);

create index event_exclusion_premises_idx on event_exclusion (premises_id);
create index event_exclusion_person_idx on event_exclusion (person_id);

-- NOTE (deferred to RPC layer): "an EventExclusion may reference only an
-- event-kind premises" (§5.2 — exclusion scopes a single event, has no effect
-- on permanent premises) is NOT enforced as a DB constraint here, because it
-- requires a cross-row check against premises.kind. event_exclude_person (§7.5)
-- owns it. A CHECK cannot reference another table; a trigger would be the
-- in-DB option but is deferred with the rest of the authorisation logic to 2b.

comment on table event_exclusion is 'data-model.md §5.2 — per-child opt-out of a single event premises.';

-- ---------------------------------------------------------------------------
-- Deny-all RLS (§8.1) — enable on every table, no policies, no client grants.
-- ---------------------------------------------------------------------------
alter table premises        enable row level security;
alter table event_exclusion enable row level security;
