-- 0004_commercial.sql
--
-- Implements docs/data-model.md §6 (Commercial entities, D3).
--
-- Governing principle: photographers pay, subjects do not. The same mechanic
-- scales from one individual photographer to a 500-pupil school without
-- separate plan tiers (§6).
--
-- Entities:
--   Subscription (§6.1) — a provider-agnostic billing entitlement owned by one
--     account. provider ∈ {apple_iap, web, invoice}; carries externalRef,
--     paidSeatCount, tier, renewsAt, trialEndsAt.
--   Licence (§6.1) — one assignable seat. kind ∈ {free_personal, paid}; owned
--     by the buyer; assigned to at most one assignee account (the human who
--     captures).
--
-- The school flow (§6.2) falls out of these directly: a Subscription funds N
-- paid Licences owned by the school account, each assigned to one staff account,
-- each licensed staffer then granted canCapture in the relevant school Clicks.
--
-- Apple Family Sharing (§6.3) is handled at the StoreKit entitlement layer, NOT
-- modelled as our own entity.
--
-- Deny-all RLS is enabled on every table; no policies; no client grants.

-- ---------------------------------------------------------------------------
-- Enumerated types (§6.1)
-- ---------------------------------------------------------------------------

-- Subscription.provider — provider-agnostic; the data model is not blocked on
-- the (pending) billing-channel decision (§6.1, §10.2).
create type subscription_provider as enum ('apple_iap', 'web', 'invoice');

-- Licence.kind (§6.1). free_personal: auto-created, one per account, valid only
-- for the account's family Click. paid: valid for any Click.
create type licence_kind as enum ('free_personal', 'paid');

-- Subscription.tier — ASSUMPTION: data-model.md §6.1 lists `tier` as a field
-- but does not enumerate its values (the commercial model deliberately avoids
-- "separate plan tiers"). Stored as free text so the billing layer (2b
-- sync_subscription) sets it from the provider without a schema change. Left as
-- text rather than an enum precisely because the tier vocabulary is unsettled.

-- ---------------------------------------------------------------------------
-- Subscription (§6.1) — a billing entitlement owned by one account.
-- ---------------------------------------------------------------------------
create table subscription (
    id              uuid primary key default gen_random_uuid(),
    -- The owning (buying) account.
    owner_id        uuid not null references account (id) on delete cascade,
    provider        subscription_provider not null,
    -- The provider's reference for this subscription (StoreKit transaction,
    -- web/invoice id). Opaque text. Unique per provider so sync is idempotent
    -- (sync_subscription reconciles by it, §7.8).
    external_ref    text not null,
    -- How many capture seats this subscription funds.
    paid_seat_count integer not null default 0,
    tier            text,
    renews_at       timestamptz,
    trial_ends_at   timestamptz,
    created_at      timestamptz not null default now(),
    constraint subscription_seat_count_nonneg check (paid_seat_count >= 0),
    constraint subscription_provider_ref_unique unique (provider, external_ref)
);

create index subscription_owner_idx on subscription (owner_id);

comment on table subscription is 'data-model.md §6.1 — provider-agnostic billing entitlement owned by one account.';

-- ---------------------------------------------------------------------------
-- Licence (§6.1) — one assignable seat.
-- ---------------------------------------------------------------------------
create table licence (
    id            uuid primary key default gen_random_uuid(),
    kind          licence_kind not null,
    -- The buyer/owner of the seat.
    owner_id      uuid not null references account (id) on delete cascade,
    -- The human who captures under it; at most one assignee. NULL = unassigned
    -- (e.g. a school seat not yet handed to a staffer). accept_licence (§7.8)
    -- is the two-sided accept half.
    assignee_id   uuid references account (id) on delete set null,
    -- A paid licence is funded by a subscription; free_personal has none. The
    -- CHECK below ties paid→subscription and free_personal→no subscription.
    subscription_id uuid references subscription (id) on delete cascade,
    created_at    timestamptz not null default now(),
    constraint licence_paid_has_subscription check (
        (kind = 'paid'          and subscription_id is not null) or
        (kind = 'free_personal' and subscription_id is null)
    )
);

create index licence_owner_idx on licence (owner_id);
create index licence_assignee_idx on licence (assignee_id);
create index licence_subscription_idx on licence (subscription_id);
-- free_personal is auto-created one per account (§6.1). A partial unique index
-- enforces "at most one free_personal per owner".
create unique index licence_one_free_personal_per_owner
    on licence (owner_id)
    where (kind = 'free_personal');

-- NOTE (deferred to RPC layer): the binding rule "a Membership may set
-- canCapture = true only if its account holds an applicable licence — free_personal
-- only for the family Click, paid for any Click" (§6.1) is enforced in
-- propose_capture/accept_capture (§7.4), not as a DB constraint, since it is a
-- cross-table, Click-category-aware predicate.

comment on table licence is 'data-model.md §6.1 — one assignable capture seat (free_personal or paid).';

-- ---------------------------------------------------------------------------
-- Deny-all RLS (§8.1) — enable on every table, no policies, no client grants.
-- ---------------------------------------------------------------------------
alter table subscription enable row level security;
alter table licence      enable row level security;
