-- 0002_crypto_artifact_storage.sql
--
-- Implements docs/data-model.md §4 (Crypto-artifact storage, D2).
--
-- The storage backing for the protocol's key hierarchy (PROTOCOL.md §3) and
-- group-key mechanics (§6). The server stores ONLY ciphertext and wraps; it
-- never holds a usable key (§4.3). Every cryptographic field below is opaque
-- bytea: this phase builds the box the ciphertext sits in, not the crypto.
--
-- The wrap chain (§4.1):
--   1. A per-person content key encrypts all six of a person's templates.
--   2. That content key is wrapped under the owner's vault key AND under each
--      Click group key the person is opted into (ContentKeyWrap).
--   3. Each Click group key is itself wrapped under every current member's
--      identity public key (GroupKeyWrap), tied to a GroupKeyVersion.
--
-- Entities: Embedding, GroupKeyVersion, ContentKeyWrap, GroupKeyWrap.
-- Deny-all RLS is enabled on every table; no policies; no client grants.

-- ---------------------------------------------------------------------------
-- Enumerated types (§4.2)
-- ---------------------------------------------------------------------------

-- ContentKeyWrap.wrappedUnder (§4.2) — a content key is wrapped under either
-- the owner's vault key or a specific Click group key version.
create type wrapped_under as enum ('vault_key', 'group_key');

-- ---------------------------------------------------------------------------
-- Embedding (§4.2) — one encrypted face template; six per person.
-- Part of §3's diagram (composition of Person) but stored here because it is
-- ciphertext. The embedding ciphertext is stored exactly ONCE under its
-- content key; the multiplicity is in the cheap content-key wraps (§4.1).
-- ---------------------------------------------------------------------------
create table embedding (
    id             uuid primary key default gen_random_uuid(),
    person_id      uuid not null references person (id) on delete cascade,
    -- templateIndex 0..5 (§4.2) — six templates per person.
    template_index smallint not null,
    -- The encrypted template, under the person's content key. Opaque bytea.
    ciphertext     bytea not null,
    -- modelVersion: the MobileFaceNet model that produced it (§4.2). Drives
    -- local re-embedding on a model upgrade (ADR-0007). Opaque label.
    model_version  text not null,
    created_at     timestamptz not null default now(),
    constraint embedding_template_index_range check (template_index between 0 and 5),
    -- One ciphertext per (person, template slot). Re-enrolment replaces in place
    -- via the RPC layer; a person never holds two ciphertexts in the same slot.
    constraint embedding_person_slot_unique unique (person_id, template_index)
);

create index embedding_person_idx on embedding (person_id);

comment on table embedding is 'data-model.md §4.2 — one encrypted face template (6 per person); opaque ciphertext.';
comment on column embedding.ciphertext is 'Encrypted template under the person content key; opaque bytea (PROTOCOL.md §3).';

-- ---------------------------------------------------------------------------
-- GroupKeyVersion (§4.2) — one generation of a Click's group key.
-- version is the optimistic-concurrency guard (PROTOCOL.md §6.5). Rotation
-- mints a new version; the prior version is then dead.
-- ---------------------------------------------------------------------------
create table group_key_version (
    id         uuid primary key default gen_random_uuid(),
    click_id   uuid not null references click (id) on delete cascade,
    -- Monotonic per-Click version counter. The RPC layer (rotate_group_key,
    -- §7.7) advances it with optimistic concurrency on expected_version.
    version    integer not null,
    created_at timestamptz not null default now(),
    -- One row per (Click, version).
    constraint group_key_version_unique unique (click_id, version),
    constraint group_key_version_positive check (version >= 1)
);

create index group_key_version_click_idx on group_key_version (click_id);

comment on table group_key_version is 'data-model.md §4.2 — one generation of a Click group key; version guards rotation (PROTOCOL.md §6.5).';

-- ---------------------------------------------------------------------------
-- ContentKeyWrap (§4.2) — a person's content key wrapped under one key.
-- When wrappedUnder = group_key, it references the specific GroupKeyVersion it
-- is wrapped under, so a rotation's re-wraps are unambiguously tied to the new
-- version (§4.2).
-- ---------------------------------------------------------------------------
create table content_key_wrap (
    id                    uuid primary key default gen_random_uuid(),
    person_id             uuid not null references person (id) on delete cascade,
    wrapped_under         wrapped_under not null,
    -- Set iff wrapped_under = group_key; NULL for vault_key wraps. The CHECK
    -- below enforces that exclusivity.
    group_key_version_id  uuid references group_key_version (id) on delete cascade,
    -- The wrapped content key. Opaque bytea.
    wrapped_content_key   bytea not null,
    created_at            timestamptz not null default now(),
    constraint content_key_wrap_group_ref_consistent check (
        (wrapped_under = 'group_key' and group_key_version_id is not null) or
        (wrapped_under = 'vault_key' and group_key_version_id is null)
    )
);

create index content_key_wrap_person_idx on content_key_wrap (person_id);
create index content_key_wrap_gkv_idx on content_key_wrap (group_key_version_id);
-- A person's content key is wrapped at most once under a given group-key
-- version (the shared-recognition wrap). Vault-key wraps are excluded (the
-- partial predicate), since group_key_version_id is NULL there.
create unique index content_key_wrap_person_gkv_unique
    on content_key_wrap (person_id, group_key_version_id)
    where (wrapped_under = 'group_key');
-- A person has at most one vault-key wrap of their content key.
create unique index content_key_wrap_person_vault_unique
    on content_key_wrap (person_id)
    where (wrapped_under = 'vault_key');

comment on table content_key_wrap is 'data-model.md §4.2 — a person content key wrapped under vault key or a group-key version; opaque bytea.';

-- ---------------------------------------------------------------------------
-- GroupKeyWrap (§4.2) — a GroupKeyVersion wrapped for one member account.
-- Only that member's Secure Enclave can unwrap it. Belongs to a
-- GroupKeyVersion; received by an Account.
-- ---------------------------------------------------------------------------
create table group_key_wrap (
    id                   uuid primary key default gen_random_uuid(),
    group_key_version_id uuid not null references group_key_version (id) on delete cascade,
    account_id           uuid not null references account (id) on delete cascade,
    -- The group key wrapped under the recipient's identity public key. Opaque.
    wrapped_group_key    bytea not null,
    created_at           timestamptz not null default now(),
    -- One wrap per (version, recipient).
    constraint group_key_wrap_version_account_unique unique (group_key_version_id, account_id)
);

create index group_key_wrap_gkv_idx on group_key_wrap (group_key_version_id);
create index group_key_wrap_account_idx on group_key_wrap (account_id);

comment on table group_key_wrap is 'data-model.md §4.2 — a group-key version wrapped for one member account; opaque bytea.';

-- ---------------------------------------------------------------------------
-- Deny-all RLS (§8.1) — enable on every table, no policies, no client grants.
-- ---------------------------------------------------------------------------
alter table embedding         enable row level security;
alter table group_key_version enable row level security;
alter table content_key_wrap  enable row level security;
alter table group_key_wrap    enable row level security;
