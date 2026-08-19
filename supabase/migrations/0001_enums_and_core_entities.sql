-- 0001_enums_and_core_entities.sql
--
-- Implements docs/data-model.md §3 (Core entities, D1).
--
-- Entities: Account, Person, Guardianship, Click, Membership, OptIn.
-- The Embedding entity (also part of §3 in the diagram) is stored alongside
-- the crypto-artifact tables in migration 0002, since it holds ciphertext.
--
-- Deny-all RLS is enabled on every table here. No policies are created and no
-- table privileges are granted to anon/authenticated. The only future access
-- path is the SECURITY DEFINER RPC surface (Phase 2b, docs/data-model.md §7-§8).
--
-- Crypto fields (identityPublicKey) are opaque bytea — this phase builds the
-- storage the ciphertext lives in; the protocol (myclick-protocol/PROTOCOL.md)
-- defines what the bytes mean.
--
-- Naming: the data model uses camelCase entity/field names; Postgres folds
-- unquoted identifiers to lowercase, so we use snake_case column names and map
-- them back to the spec in supabase/README.md. Table names are singular to
-- match the spec's entity names.

-- ---------------------------------------------------------------------------
-- Enumerated types (§3.1, §3.3)
-- ---------------------------------------------------------------------------

-- Account.authProvider — discriminator, not a hard binding (§3.1). v1 ships
-- email magic link only; federated providers are addable later by extending
-- this enum (ALTER TYPE ... ADD VALUE), with no schema change.
create type auth_provider as enum ('email');

-- Person.ageBand — drives re-enrolment cadence (PROTOCOL.md §4.5). The exact
-- band boundaries are a protocol/UX concern; the storage carries the label.
-- ASSUMPTION: band labels are not enumerated in data-model.md §3.1; chosen a
-- sensible child/adult split with an explicit "unknown" default. The RPC layer
-- (2b) owns the cadence semantics.
create type age_band as enum ('unknown', 'infant', 'child', 'teen', 'adult');

-- Guardianship.role (§3.2) — exactly one primary per Person; any number of co.
create type guardianship_role as enum ('primary', 'co');

-- Click.category (§3.1).
create type click_category as enum ('family', 'school', 'peer');

-- Membership.state and OptIn.state — lifecycle stamps. State-stamped, not
-- exception-driven (§7.1). A membership/opt-in created under approval is
-- 'pending' until an admin acts; 'active'/'approved' is the live state.
create type membership_state as enum ('pending', 'active', 'left', 'removed');
create type optin_state as enum ('pending', 'approved', 'rejected', 'opted_out');

-- ---------------------------------------------------------------------------
-- Account (§3.1) — the principal. One human, one account, always.
-- ---------------------------------------------------------------------------
create table account (
    id                  uuid primary key default gen_random_uuid(),
    -- auth.uid() resolves to this account inside an RPC (§8.4). FK to
    -- auth.users is intentionally omitted in this phase: auth wiring lands in
    -- 2c. auth_ref carries the provider's reference for the account (§3.1).
    auth_provider       auth_provider not null default 'email',
    auth_ref            text not null,
    -- The account's Secure Enclave public key (PROTOCOL.md §3.1). Opaque bytea;
    -- the private key never leaves the device. Nullable: an account exists
    -- before a device has published its identity key (publish_identity_key, 2b).
    identity_public_key bytea,
    -- licenceState (§3.1): a denormalised convenience stamp. The authoritative
    -- entitlement lives in Subscription/Licence (§6, migration 0004). Nullable
    -- until first computed by the RPC layer.
    licence_state       text,
    created_at          timestamptz not null default now(),
    -- Soft-delete window: close_account() soft-deletes for 30 days, then hard-
    -- deletes (§7.2, PROTOCOL.md §9.5 "Account close"). NULL = live.
    --
    -- [CITATION CORRECTED BY 0135, which also restates this column's SQL comment:
    -- §8.5 is "The residual, stated plainly", about the capture-time on-disk
    -- original, not the account lifecycle. And the hard delete this line promises
    -- did not exist until 0135 built it — public.purge_closed_accounts, shipped
    -- disarmed. Nothing anywhere clears closed_at, so a close is one-way and the
    -- 30-day window has no recovery path in the schema.]
    closed_at           timestamptz,
    -- One account per provider reference.
    constraint account_auth_ref_unique unique (auth_provider, auth_ref)
);

comment on table account is 'data-model.md §3.1 — the login and principal. One human, one account.';
comment on column account.identity_public_key is 'PROTOCOL.md §3.1 Secure Enclave public key; opaque bytea.';

-- ---------------------------------------------------------------------------
-- Person (§3.1) — an enrolled human (the holder, or a child).
-- ---------------------------------------------------------------------------
create table person (
    id           uuid primary key default gen_random_uuid(),
    display_name text not null,
    -- isSelf distinguishes the holder's own face from a dependent's (§3.1).
    is_self      boolean not null default false,
    age_band     age_band not null default 'unknown',
    created_at   timestamptz not null default now()
);

comment on table person is 'data-model.md §3.1 — an enrolled human (holder or child).';

-- ---------------------------------------------------------------------------
-- Guardianship (§3.2) — Account-to-Person link conferring management rights.
-- ---------------------------------------------------------------------------
create table guardianship (
    id         uuid primary key default gen_random_uuid(),
    account_id uuid not null references account (id) on delete cascade,
    person_id  uuid not null references person (id) on delete cascade,
    role       guardianship_role not null,
    created_at timestamptz not null default now(),
    -- An account guards a given person at most once.
    constraint guardianship_account_person_unique unique (account_id, person_id)
);

-- Exactly one primary guardianship per Person (§3.2). A partial unique index
-- enforces "at most one primary"; the RPC layer guarantees "at least one"
-- (create_person always mints the caller's primary guardianship, §7.3).
create unique index guardianship_one_primary_per_person
    on guardianship (person_id)
    where (role = 'primary');

create index guardianship_person_idx on guardianship (person_id);
create index guardianship_account_idx on guardianship (account_id);

comment on table guardianship is 'data-model.md §3.2 — Account-to-Person management link; exactly one primary per person.';

-- ---------------------------------------------------------------------------
-- Click (§3.1) — the universal grouping primitive.
-- ---------------------------------------------------------------------------
create table click (
    id          uuid primary key default gen_random_uuid(),
    name        text not null,
    category    click_category not null,
    created_at  timestamptz not null default now(),
    -- archive_click()/delete_click() (§7.4). NULL = live.
    archived_at timestamptz
);

comment on table click is 'data-model.md §3.1 — the universal grouping primitive (family/school/peer).';

-- ---------------------------------------------------------------------------
-- Membership (§3.1, §3.3) — Account-to-Click link.
-- canCapture and isAdmin are account-level rights and live here (§3.3).
-- ---------------------------------------------------------------------------
create table membership (
    id          uuid primary key default gen_random_uuid(),
    account_id  uuid not null references account (id) on delete cascade,
    click_id    uuid not null references click (id) on delete cascade,
    can_capture boolean not null default false,
    is_admin    boolean not null default false,
    state       membership_state not null default 'pending',
    created_at  timestamptz not null default now(),
    -- An account is a member of a given Click at most once.
    constraint membership_account_click_unique unique (account_id, click_id)
);

create index membership_click_idx on membership (click_id);
create index membership_account_idx on membership (account_id);
-- Fast capturer-ACL lookup: which members of a Click may capture (§3.3,
-- founding-brief capturer ACL). Partial index keeps it small.
create index membership_capturers_idx on membership (click_id) where (can_capture);

-- NOTE (deferred to RPC layer): "canCapture = true only if the account holds an
-- applicable licence" (§6.1) is NOT enforced as a DB constraint here, because it
-- is a cross-table, licence-scope-aware rule (free_personal valid only for the
-- family Click; paid valid for any). propose_capture/accept_capture (§7.4) own it.

comment on table membership is 'data-model.md §3.1/§3.3 — Account-to-Click link; carries canCapture + isAdmin.';

-- ---------------------------------------------------------------------------
-- OptIn (§3.1, §3.3) — Person-to-Click link; the recognition roster.
-- is_biometrically_enrolled is NOT a stored flag — it is derived as "has an
-- approved OptIn for this Click" (§3.3).
-- ---------------------------------------------------------------------------
create table optin (
    id          uuid primary key default gen_random_uuid(),
    person_id   uuid not null references person (id) on delete cascade,
    click_id    uuid not null references click (id) on delete cascade,
    state       optin_state not null default 'pending',
    -- optedInAt (§3.1): when the opt-in was created/requested.
    opted_in_at timestamptz not null default now(),
    -- consent_ref: the guardian's consent reference passed to opt_in_person
    -- (§7.5). Opaque text; nullable until the RPC layer supplies it.
    consent_ref text,
    created_at  timestamptz not null default now(),
    -- A person has at most one opt-in row per Click.
    constraint optin_person_click_unique unique (person_id, click_id)
);

create index optin_click_idx on optin (click_id);
create index optin_person_idx on optin (person_id);
-- The recognition roster of a Click is exactly its approved opt-ins (§3.3).
-- Partial index makes roster reads cheap.
create index optin_roster_idx on optin (click_id) where (state = 'approved');

comment on table optin is 'data-model.md §3.1/§3.3 — Person-to-Click roster link; enrolment is derived from approved state.';

-- ---------------------------------------------------------------------------
-- Deny-all RLS (§8.1)
-- Enable RLS on every table; create NO policies. With RLS on and no policy,
-- anon/authenticated are denied all row access. SECURITY DEFINER RPCs (2b)
-- run as the table owner and bypass RLS; they are the only access path.
-- Table privileges are NOT granted to anon/authenticated (Postgres default).
-- ---------------------------------------------------------------------------
alter table account      enable row level security;
alter table person       enable row level security;
alter table guardianship enable row level security;
alter table click        enable row level security;
alter table membership   enable row level security;
alter table optin        enable row level security;
