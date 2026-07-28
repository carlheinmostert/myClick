-- 0107_organisation_flow_pool.sql
--
-- ADR-0055 — the organisation is the Flow pooling unit. ADR-0042 pools Flow
-- across a household of up to six via Apple Family Sharing; a school is not a
-- household and routinely has more than six staff, so the institutional pool
-- has to be ours.
--
-- THIS IS THE WHOLE POOL, NOT A BYTE COUNTER. Founder decision D6, 2026-07-28.
-- flow_usage_period (migration 0076) is deliberately a bare counter and says so:
-- allowances and Expansion Packs are "the pricing layer, not this counter". The
-- organisation pool cannot be, because ADR-0042 §2.5's 80% and 90% warnings, its
-- grace window and its publishing pause all need a denominator, and the portal's
-- most important screen is the gauge that shows it. So the allowance lives here.
--
--   bytes_used      the exact accumulator, in bytes, because that is what
--                   _flow_debit is handed; rounding into gigabytes per delivery
--                   would drift.
--   consumed_gb     a STORED GENERATED column over bytes_used, so the design's
--                   named field exists, is always correct, and cannot fall out of
--                   step with the counter it summarises.
--   bundled_gb      the seat allowance: 200 GB per ASSIGNED photographer seat
--                   (ADR-0042). Recomputed on every debit and every pack credit
--                   by _organisation_flow_reconcile_exhaustion, and STORED rather
--                   than derived at read time so the portal gauge and the publish
--                   guard read the same number and closed periods keep a truthful
--                   record. Accepted cost: it can lag a mid-period seat
--                   assignment by at most one delivery.
--   exhausted_at    the instant consumption first crossed the allowance. It is
--                   what makes ADR-0042's grace window expressible at all, and it
--                   is cleared again if the allowance later covers consumption
--                   (a pack credit, or another photographer seat assigned).
--
-- THE PREPAID PACK IS NOT ON THIS ROW, AND THAT IS THE POINT (founder decision
-- D9, 2026-07-28). This row is keyed on a calendar month and lives one month. A Flow
-- Expansion Pack has a roughly twelve-month runway of ITS OWN (ADR-0042), so a
-- pack stored here died at midnight on the last day of the month it was bought
-- in: the next debit minted a fresh row with a zero balance and a null expiry,
-- the gauge read only the current month, and nothing carried a balance forward.
-- A school buying 20 GB on 20 August silently lost the remainder on 1 September.
-- The pack therefore has its own per-organisation row below. Seeding it forward
-- each month was the other option and was rejected: it makes every period row a
-- copy of a fact that belongs to the organisation, and a copy is a thing that can
-- drift.

create table if not exists public.organisation_flow_period (
    organisation_id uuid not null references public.organisation (id) on delete cascade,
    period_start    date not null,
    period_end      date not null,
    bytes_used      bigint  not null default 0,
    consumed_gb     numeric(18,6) generated always as (bytes_used / 1073741824.0) stored,
    bundled_gb      numeric(12,2) not null default 0,
    exhausted_at    timestamptz,
    updated_at      timestamptz not null default now(),
    primary key (organisation_id, period_start),
    constraint organisation_flow_period_window check (period_end > period_start),
    constraint organisation_flow_period_non_negative
        check (bytes_used >= 0 and bundled_gb >= 0)
);

create index if not exists organisation_flow_period_exhausted_idx
    on public.organisation_flow_period (organisation_id, exhausted_at)
    where exhausted_at is not null;

-- THE PREPAID FLOW EXPANSION PACK, ONE ROW PER ORGANISATION.
--
--   balance_gb   the gigabytes on this runway as at the last credit: what was
--                still live then, plus what was bought then. No delivery ever
--                decrements it. What a given period may DRAW on is this balance
--                net of the overflow of the periods since that credit, computed by
--                _organisation_flow_pack_available — so the drawdown is
--                arithmetic over the one accumulator (the bytes_used counters on
--                the period rows) rather than a second ledger that could be
--                double-decremented by a retry or fall out of step with the first.
--   expires_at   ADR-0042's roughly twelve-month runway. A pack past this instant
--                contributes nothing to the allowance, in ANY period. It is
--                REPLACED by a later credit rather than accumulated, because a
--                balance has one runway and the newest purchase sets it.
--   charged_from the first period whose overflow draws on this balance: the period
--                of the most recent credit, ALWAYS. Every credit moves it there
--                and settles balance_gb to the live remainder in the same
--                statement, so the two always describe the same instant. That is
--                what stops overflow a previous pack could not fund being charged
--                against a later purchase — a school that buys a second pack gets
--                the headroom it paid for, whatever the months behind it did.

create table if not exists public.organisation_flow_pack (
    organisation_id uuid primary key references public.organisation (id) on delete cascade,
    balance_gb      numeric(12,2) not null default 0,
    expires_at      timestamptz,
    charged_from    date not null,
    credited_at     timestamptz not null default now(),
    updated_at      timestamptz not null default now(),
    constraint organisation_flow_pack_non_negative check (balance_gb >= 0)
);

alter table public.organisation_flow_period enable row level security;
alter table public.organisation_flow_pack   enable row level security;
revoke all on public.organisation_flow_period from anon, authenticated;
revoke all on public.organisation_flow_pack   from anon, authenticated;

comment on table public.organisation_flow_period is
    'ADR-0055 / ADR-0042 — the organisation Flow pool for one billing period: the bytes delivered, the seat bundle they are drawn against, and the instant the allowance was first crossed. The institutional counterpart of flow_usage_period, and unlike that counter it carries the allowance, because the warnings, the grace window and the publishing pause all need a denominator. It carries the month''s usage and the month''s bundle ONLY: a prepaid pack outlives the month and lives in organisation_flow_pack. One photographer can exhaust the pool for the whole organisation; that is the intended shared-pool behaviour.';
comment on column public.organisation_flow_period.consumed_gb is
    'Generated from bytes_used. Never written directly — the counter is bytes, this is the gigabyte view of it.';
comment on column public.organisation_flow_period.bundled_gb is
    'ADR-0042 — 200 GB per ASSIGNED photographer seat, recomputed on every debit and every pack credit.';
comment on column public.organisation_flow_period.exhausted_at is
    'ADR-0042 §2.5 — when consumption first crossed bundled_gb + the live pack headroom available to this period. The grace window runs from here; publishing pauses after it. Cleared if the allowance later covers consumption.';
comment on table public.organisation_flow_pack is
    'ADR-0042 / ADR-0055 — the organisation''s prepaid Flow Expansion Pack. ONE ROW PER ORGANISATION, deliberately not per period: the runway is roughly twelve months and a pack kept on the monthly period row was destroyed at every calendar-month boundary. Written only by credit_organisation_flow_pack. Every read of the BALANCE goes through _organisation_flow_pack_available, which is what enforces the expiry once for every caller; get_organisation_flow_pool is the one function that also reads expires_at straight off this row, deliberately and unfiltered, so the gauge can name the date a runway lapsed.';
comment on column public.organisation_flow_pack.balance_gb is
    'The gigabytes on this runway as at the last credit: what was still live then plus what was bought then. Never decremented by a delivery — the balance remaining is derived from the period rows'' overflow, so the pack is drawn down only after bundled_gb is spent — and rewritten only by credit_organisation_flow_pack.';
comment on column public.organisation_flow_pack.charged_from is
    'The first period whose overflow draws on this balance: the period of the most recent credit, always. Every credit moves it here and settles balance_gb to the live remainder in the same statement, so over-draw from a period that CLOSED before the credit is never charged against a later purchase. The period of the credit itself is deliberately outside that settlement: it is the lower bound of the window rather than a member of it, and every reader subtracts its own overflow from the combined balance, so a top-up pays off what the current month has already over-spent before it hands out headroom.';
