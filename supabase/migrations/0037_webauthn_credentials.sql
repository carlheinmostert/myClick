-- 0037_webauthn_credentials.sql
--
-- PASSKEY (WebAuthn / FIDO2) credential + challenge store — Slice A of the passkey
-- authentication design (ADR-0017, docs/superpowers/specs/2026-06-26-authentication-passkey-design.md §6).
--
-- WHAT THIS ADDS. Two tables that back passwordless, email-anchored, passkey-primary
-- sign-in:
--   * webauthn_credential — one row per registered public key, linked to the account
--     UUID (auth.users.id), NEVER to the email string (so a future email change can
--     never orphan a credential — ADR-0017 §2.1). One account -> many credentials (one
--     per platform / ecosystem). The server stores only the PUBLIC half of the keypair;
--     the private half never leaves the device's Secure Enclave / iCloud Keychain.
--   * webauthn_challenge — short-lived, single-purpose challenge rows that the
--     register/login begin functions write and the finish functions consume + verify
--     against. Expired rows are swept by expires_at (indexed); a finish function deletes
--     the row it consumed so a challenge is strictly one-shot.
--
-- THE RPC DOOR (CLAUDE.md "no direct DB access"; data-model.md §2). Consistent with the
-- whole schema, BOTH tables are deny-all: RLS is enabled and NO permissive policy is
-- granted to anon or authenticated, so neither the publishable-key client nor a signed-in
-- JWT can read or write these tables directly. The four passkey edge functions
-- (passkey-register-begin / -finish, passkey-login-begin / -finish) run with the
-- SERVICE-ROLE key, which BYPASSES RLS by design — that is the only path that touches
-- these rows, exactly mirroring the SECURITY DEFINER RPC door used elsewhere. There are
-- deliberately no SECURITY DEFINER RPCs here: WebAuthn verification (origin, challenge
-- freshness, signature, counter monotonicity) lives in the edge functions where the
-- audited @simplewebauthn/server library runs, not in plpgsql.
--
-- IDEMPOTENT + ADDITIVE. Every object is guarded (IF NOT EXISTS / CREATE OR REPLACE-free
-- DDL is wrapped in existence guards), so re-applying this migration is a no-op. Nothing
-- here alters an existing table.

-- ---------------------------------------------------------------------------
-- webauthn_credential — registered passkey public keys, one row per credential.
-- ---------------------------------------------------------------------------
create table if not exists public.webauthn_credential (
    id            uuid primary key default gen_random_uuid(),
    -- The owning account. The credential hangs off the immutable account UUID, never the
    -- email (ADR-0017 §2.1). ON DELETE CASCADE so deleting the auth user reaps their keys.
    account_id    uuid not null references auth.users(id) on delete cascade,
    -- The WebAuthn credential id (base64url), unique across all accounts. The login-finish
    -- function looks a credential up by this to find the public key to verify against.
    credential_id text not null unique,
    -- The COSE public key bytes (the public half of the passkey). The only key material
    -- the server holds; verification uses it, it can never sign.
    public_key    bytea not null,
    -- The authenticator's signature counter. Clone-detection: login-finish enforces this
    -- moves strictly forward (a repl/clone that reuses an old counter is rejected).
    sign_count    bigint not null default 0,
    -- The transports the authenticator advertised (e.g. {internal, hybrid}); used to build
    -- allowCredentials hints on login-begin. Nullable — not always present.
    transports    text[],
    -- The authenticator model id (AAGUID), informational (e.g. surfaced in passkey mgmt).
    aaguid        text,
    -- A human label for the passkey-management UI ("iPhone", "1Password"). Nullable.
    label         text,
    created_at    timestamptz not null default now(),
    -- Stamped by login-finish on each successful assertion. Nullable until first use.
    last_used_at  timestamptz
);

-- Lookups by owner (passkey management list; allowCredentials on login-begin).
create index if not exists webauthn_credential_account_id_idx
    on public.webauthn_credential (account_id);
-- (credential_id already has a UNIQUE index from the column constraint above.)

comment on table public.webauthn_credential is
    'ADR-0017 / passkey design spec §6 — registered passkey public keys. One row per credential, linked to the account UUID (auth.users.id), never the email. Stores only the PUBLIC key half; the private key never leaves the device Secure Enclave / iCloud Keychain. Deny-all RLS: written and read ONLY by the service-role passkey edge functions (passkey-register/login-*), which bypass RLS — the RPC-door model (CLAUDE.md no-direct-DB-access).';

-- ---------------------------------------------------------------------------
-- webauthn_challenge — short-lived, single-purpose WebAuthn challenges.
-- ---------------------------------------------------------------------------
create table if not exists public.webauthn_challenge (
    id         uuid primary key default gen_random_uuid(),
    -- The account this challenge is for. For REGISTRATION it is the authenticated caller's
    -- account. For AUTHENTICATION (login) it is the account resolved from the supplied email
    -- by login-begin (the email -> account_id resolution happens server-side with the service
    -- role, so the unauthenticated login-begin never trusts a client-supplied account id).
    -- Nullable to leave room for a future usernameless / discoverable-credential login where
    -- the account is only known at finish time; today both kinds set it.
    account_id uuid references auth.users(id) on delete cascade,
    -- The base64url challenge bytes the begin function generated and the finish function
    -- must match the device's signed/attested response against.
    challenge  text not null,
    -- Which ceremony this challenge belongs to. A finish function only consumes a challenge
    -- of the matching kind, so a registration challenge can never satisfy a login and v.v.
    kind       text not null check (kind in ('registration', 'authentication')),
    created_at timestamptz not null default now(),
    -- Short TTL (set by the begin function, e.g. now() + 5 min). finish rejects an expired
    -- row; a sweep can delete where expires_at < now().
    expires_at timestamptz not null
);

-- Expiry sweep + the finish-time freshness check both scan by expiry.
create index if not exists webauthn_challenge_expires_at_idx
    on public.webauthn_challenge (expires_at);
-- Finding the live challenge for an account during a ceremony.
create index if not exists webauthn_challenge_account_id_idx
    on public.webauthn_challenge (account_id);

comment on table public.webauthn_challenge is
    'ADR-0017 / passkey design spec §6 — short-lived, single-purpose WebAuthn challenges. Written by passkey-*-begin, consumed + deleted by passkey-*-finish (one-shot). kind pins the ceremony (registration vs authentication). Deny-all RLS: service-role edge functions only.';

-- ---------------------------------------------------------------------------
-- RLS — enable on both, deny-all (NO anon/authenticated policy). The service role
-- bypasses RLS, so the passkey edge functions are the only readers/writers; the
-- publishable-key client and signed-in JWTs can never touch these tables directly.
-- This mirrors the deny-all + RPC-door model used across the schema (data-model.md §2).
-- ---------------------------------------------------------------------------
alter table public.webauthn_credential enable row level security;
alter table public.webauthn_challenge  enable row level security;
