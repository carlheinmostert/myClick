-- 0104_organisation_foundation.sql
--
-- ADR-0055 — the Organisation is a commercial entity OUTSIDE the encryption
-- boundary. It holds no group key, no ciphertext, no roster, no premises, and
-- has no relationship to any Click. The server reads it in full because it must
-- invoice against it.
--
-- Tables only; the functions live in supabase/schema/functions (ADR-0050).

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'organisation_state'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.organisation_state as enum ('active', 'suspended', 'closed');
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'organisation_role'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.organisation_role as enum ('admin', 'member');
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'organisation_member_state'
                    and t.typnamespace = 'public'::regnamespace) then
    -- No 'invited' value. An organisation invitation is a bearer token that names
    -- nobody (migration 0105), so no membership row exists until the invitee
    -- presents it; there is never an account to hold an 'invited' state. The
    -- outstanding-invitation view reads public.organisation_invitation instead.
    --
    -- 'removed' is TERMINAL for every token, however fresh (founder decision,
    -- 2026-07-27), exactly as it is for join_click. accept_organisation_invitation
    -- refuses a removed account outright; reinstate_organisation_member is the
    -- ONLY path from 'removed' back to 'active', and it is admin-gated.
    create type public.organisation_member_state as enum ('active', 'removed');
  end if;
end $$;

create table if not exists public.organisation (
    id                     uuid primary key default gen_random_uuid(),
    -- A business name, not PII of a child. The server needs it to invoice.
    name                   text not null,
    billing_email          text not null,
    -- Operator-set only (set_organisation_discount, granted to nobody).
    discount_percent       numeric(5,2) not null default 0,
    salesperson_account_id uuid references public.account (id) on delete set null,
    state                  public.organisation_state not null default 'active',
    created_by             uuid references public.account (id) on delete set null,
    created_at             timestamptz not null default now(),
    constraint organisation_discount_range check (discount_percent >= 0 and discount_percent <= 100)
);

create index if not exists organisation_salesperson_idx
    on public.organisation (salesperson_account_id);

create table if not exists public.organisation_membership (
    organisation_id uuid not null references public.organisation (id) on delete cascade,
    account_id      uuid not null references public.account (id) on delete cascade,
    role            public.organisation_role not null default 'member',
    state           public.organisation_member_state not null default 'active',
    -- The moment the account FIRST joined: for a token accept, minting and joining
    -- are the same instant, so there is one stamp and not an invited/accepted pair.
    -- ORIGINAL TENURE, never current tenure (founder decision D5, 2026-07-28).
    -- reinstate_organisation_member deliberately does NOT rewrite this, so a
    -- readmitted member keeps their place in list_organisation_members' ordering
    -- rather than sorting as a fresh joiner. If a rejoin instant is ever wanted it
    -- is a separate reinstated_at column, not a clobber of this one.
    joined_at       timestamptz not null default now(),
    -- When the admin removed them. A RECORD, never a comparison operand: removal
    -- is terminal for every token, so no accept path compares an invitation's
    -- created_at against this. reinstate_organisation_member clears it.
    removed_at      timestamptz,
    primary key (organisation_id, account_id)
);

create index if not exists organisation_membership_account_idx
    on public.organisation_membership (account_id);

alter table public.organisation            enable row level security;
alter table public.organisation_membership enable row level security;
revoke all on public.organisation            from anon, authenticated;
revoke all on public.organisation_membership from anon, authenticated;

comment on table public.organisation is
    'ADR-0055 — commercial entity outside the encryption boundary. Owns subscriptions, pools Flow, may sponsor receive licences. Never a Click; holds no key and no ciphertext.';
comment on table public.organisation_membership is
    'ADR-0055 — who belongs to an organisation and in what role. Carries no cryptographic meaning; holding a seat is a separate fact (public.licence).';
