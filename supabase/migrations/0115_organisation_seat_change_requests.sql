-- 0115_organisation_seat_change_requests.sql
--
-- The console's buy chrome needs somewhere to put what an administrator asked for.
--
-- WHY THIS ORDINAL IS GENUINELY NEEDED, said plainly. The dashboard's steppers and
-- its commit button have to record something durable, and there is no table
-- anywhere in the schema that can hold a requested seat count. Folding it into 0113
-- (per-photographer Flow accounting) or 0114 (addressed invitations) would file it
-- under a heading that does not describe it, and on this project the migration
-- titles are how the history is navigated.
--
-- THERE IS NO PAYMENT RAIL FOR AN ORGANISATION AND THIS TABLE MUST NOT IMPLY ONE.
-- No money column, no currency, no price, no invoice reference. The console button
-- reads "Request these changes", never "Buy": it records a request and charges
-- nobody. Wiring a seat change to an actual purchase is the same later slice that
-- wires everything else to a processor, and sync_organisation_subscription — the
-- function that actually mints and retires seats — stays granted to nobody.
--
-- ABSOLUTE TARGETS, NOT DELTAS. target_photographer_seats and
-- target_streaming_seats are what the organisation wants to END UP WITH. A delta
-- recorded against a moving inventory goes stale the moment anything else changes,
-- and an operator reading the row a week later cannot tell what it meant.
-- flow_pack_topup_gb is the one exception and is deliberately an AMOUNT rather than
-- a target: the prepaid pack cannot go down, so "top up by N" is the only shape the
-- request can have.
--
-- ONE OPEN REQUEST AT A TIME, enforced by the RPC rather than by a constraint:
-- request_organisation_seat_change marks any prior open request 'withdrawn' before
-- it inserts, so "the newest open request" is unambiguous and the dashboard never
-- has to choose between two.

create table if not exists public.organisation_seat_change_request (
    id                        uuid primary key default gen_random_uuid(),
    organisation_id           uuid not null references public.organisation (id) on delete cascade,
    requested_by              uuid not null references public.account (id) on delete cascade,
    target_photographer_seats integer not null,
    target_streaming_seats    integer not null,
    flow_pack_topup_gb        numeric(12,2) not null default 0,
    note                      text,
    state                     text not null default 'open',
    requested_at              timestamptz not null default now(),
    settled_at                timestamptz,
    settled_note              text,
    constraint organisation_seat_change_request_targets_check
        check (target_photographer_seats >= 0 and target_streaming_seats >= 0),
    constraint organisation_seat_change_request_topup_check
        check (flow_pack_topup_gb >= 0),
    constraint organisation_seat_change_request_state_check
        check (state in ('open', 'withdrawn', 'fulfilled')),
    -- 'open' and settled_at travel together in both directions. A settled row with no
    -- instant, or an open row carrying one, is a half-state nobody has copy for.
    constraint organisation_seat_change_request_settled_check
        check ((state = 'open') = (settled_at is null))
);

alter table public.organisation_seat_change_request enable row level security;
revoke all on public.organisation_seat_change_request from anon, authenticated;

-- The dashboard's only query: the newest OPEN request for one organisation.
create index if not exists organisation_seat_change_request_open_idx
    on public.organisation_seat_change_request (organisation_id, requested_at desc)
    where state = 'open';

comment on table public.organisation_seat_change_request is
    'A recorded REQUEST to change an Organisation''s seat counts or top up its prepaid Flow pack. It records an intention and charges nobody: there is no payment rail for an Organisation yet, no invoice behind it, and no RPC in this wave mints or retires a seat because of it. Seat counts are ABSOLUTE TARGETS, not deltas, because a delta against a moving inventory goes stale; the pack figure is a top-up AMOUNT because a pack cannot go down. Deny-all: RLS on with no policies, anon and authenticated revoked; created and withdrawn by admins through admin-gated SECURITY DEFINER RPCs, and settled only by an operator through a function granted to nobody.';
comment on column public.organisation_seat_change_request.target_photographer_seats is
    'How many photographer seats the Organisation wants to hold in total. Floored at the number currently HANDED OUT: a request cannot ask for fewer seats than there are people holding one.';
comment on column public.organisation_seat_change_request.target_streaming_seats is
    'How many streaming seats the Organisation wants to hold in total. Floored at the number currently handed out, same as the photographer target. Photographer and streaming are counted and floored independently.';
comment on column public.organisation_seat_change_request.flow_pack_topup_gb is
    'Gigabytes of prepaid Flow Expansion Pack requested ON TOP of the current balance. An AMOUNT, not a target: a pack rolls over and cannot be reduced, so there is nothing a lower target could mean. Zero when the request is seats only.';
comment on column public.organisation_seat_change_request.state is
    'open (awaiting an operator), withdrawn (the admin cancelled it, or a newer request superseded it), or fulfilled (an operator applied it). Terminal states carry settled_at and may carry settled_note.';
