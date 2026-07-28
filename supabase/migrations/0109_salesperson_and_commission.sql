-- 0109_salesperson_and_commission.sql
--
-- ADR-0055 §2.5 — the salesperson is a MUTABLE ASSIGNMENT over an IMMUTABLE
-- LEDGER. organisation.salesperson_account_id is current state; commission
-- accruals are history, each recording the revenue and the rate at the time it
-- was computed, so a later rate change or reassignment can never rewrite them.

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'salesperson_state'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.salesperson_state as enum ('active', 'inactive');
  end if;
end $$;

create table if not exists public.salesperson (
    account_id           uuid primary key references public.account (id) on delete cascade,
    default_rate_percent numeric(5,2) not null default 0,
    state                public.salesperson_state not null default 'active',
    created_at           timestamptz not null default now(),
    constraint salesperson_rate_range check (default_rate_percent >= 0 and default_rate_percent <= 100)
);

create table if not exists public.commission_accrual (
    id                    uuid primary key default gen_random_uuid(),
    organisation_id       uuid not null references public.organisation (id) on delete cascade,
    salesperson_account_id uuid not null references public.account (id) on delete restrict,
    period_start          date not null,
    period_end            date not null,
    -- Net of processor fees and AFTER the organisation discount, per ADR-0055.
    net_revenue           numeric(12,2) not null,
    -- The rate AT THE TIME. Never re-read from the salesperson row.
    rate_percent          numeric(5,2) not null,
    amount                numeric(12,2) not null,
    created_at            timestamptz not null default now(),
    constraint commission_accrual_period unique (organisation_id, period_start, period_end)
);

create index if not exists commission_accrual_salesperson_idx
    on public.commission_accrual (salesperson_account_id, period_start);

create table if not exists public.commission_payout (
    id                     uuid primary key default gen_random_uuid(),
    salesperson_account_id uuid not null references public.account (id) on delete restrict,
    period_covered         daterange not null,
    amount                 numeric(12,2) not null,
    paid_at                timestamptz,
    reference              text,
    method                 text,
    created_at             timestamptz not null default now()
);

alter table public.salesperson        enable row level security;
alter table public.commission_accrual enable row level security;
alter table public.commission_payout  enable row level security;
revoke all on public.salesperson        from anon, authenticated;
revoke all on public.commission_accrual from anon, authenticated;
revoke all on public.commission_payout  from anon, authenticated;

comment on table public.commission_accrual is
    'ADR-0055 §2.5 — immutable commission history. Records the rate and the revenue at the time; reassigning or removing a salesperson affects future periods only.';

alter table public.organisation
    add column if not exists commission_rate_override numeric(5,2);

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'organisation_commission_override_range') then
    alter table public.organisation add constraint organisation_commission_override_range
        check (commission_rate_override is null
               or (commission_rate_override >= 0 and commission_rate_override <= 100));
  end if;
end $$;

comment on column public.organisation.commission_rate_override is
    'ADR-0055 §2.5 — per-organisation commission rate, overriding the salesperson default. NULL means use the default.';
