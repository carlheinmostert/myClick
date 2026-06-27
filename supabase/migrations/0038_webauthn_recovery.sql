-- 0038_webauthn_recovery.sql
--
-- PASSKEY RECOVERY COOLDOWN + EVER-BOOTSTRAPPED MARKER — Slice D of the passkey
-- authentication design (ADR-0017 §2.5 / §3, passkey design spec §5.4 / §11).
--
-- WHAT THIS ADDS. Two tables that back the hardened, lost-all-passkeys recovery rail. The
-- magic-link verifies the inbox, but issuing a NEW passkey is then gated behind a deliberate
-- cooldown (default 6 hours, spec §5.4 / §12) with a one-tap cancel — so a momentary email
-- compromise can be caught before it mints a credential.
--
--   * webauthn_account_state — the durable "this account has EVER had a passkey" marker. Set
--     ONCE (the first time a credential is registered, by passkey-register-finish), and NEVER
--     cleared by deleting credentials. This is what distinguishes "brand-new account setting up
--     its first passkey" (current=0 AND not-bootstrapped -> NO cooldown, that is normal first
--     enrolment) from "account that lost all its passkeys" (current=0 AND bootstrapped ->
--     RECOVERY, cooldown applies). Without this durable flag those two states are
--     indistinguishable at register-begin time.
--   * webauthn_recovery — at most one active recovery per account. armed_at/expires_at bound
--     the cooldown window; cancel_token is the unguessable secret carried in the (deferred)
--     email cancel link and accepted by passkey-recovery-cancel; canceled_at marks an aborted
--     recovery. A new arm clears/replaces any prior row for the account (one active record).
--
-- THE RPC DOOR (CLAUDE.md "no direct DB access"; data-model.md §2). Consistent with migration
-- 0037 and the whole schema, BOTH tables are DENY-ALL: RLS is enabled and NO permissive policy
-- is granted to anon or authenticated, so neither the publishable-key client nor a signed-in
-- JWT can read or write these tables directly. Only the service-role passkey edge functions
-- (passkey-register-begin/-finish, passkey-recovery-status, passkey-recovery-cancel), which
-- BYPASS RLS by design, touch these rows — exactly the SECURITY DEFINER RPC door used elsewhere.
--
-- IDEMPOTENT + ADDITIVE. Every object is guarded (IF NOT EXISTS), so re-applying this migration
-- is a no-op. Nothing here alters an existing table.

-- ---------------------------------------------------------------------------
-- webauthn_account_state — the durable "ever had a passkey" marker, one row per account.
-- ---------------------------------------------------------------------------
create table if not exists public.webauthn_account_state (
    -- One row per account; the account UUID IS the primary key. CASCADE so deleting the auth
    -- user reaps the marker (a genuinely deleted account is no longer "bootstrapped").
    account_id          uuid primary key references auth.users(id) on delete cascade,
    -- When the account FIRST registered a passkey. Set once by passkey-register-finish and never
    -- updated, so it remains the historical "this account has ever had a passkey" fact even after
    -- every credential is later deleted.
    first_registered_at timestamptz not null default now()
);

comment on table public.webauthn_account_state is
    'ADR-0017 §2.5 / passkey design spec §5.4 — the durable "this account has EVER had a passkey" marker. One row per account, written ONCE by passkey-register-finish and never cleared by credential deletion. Distinguishes first-passkey enrolment (no cooldown) from lost-all-passkeys recovery (cooldown). Deny-all RLS: service-role edge functions only.';

-- ---------------------------------------------------------------------------
-- webauthn_recovery — the armed recovery cooldown, at most one active row per account.
-- ---------------------------------------------------------------------------
create table if not exists public.webauthn_recovery (
    id           uuid primary key default gen_random_uuid(),
    -- The account whose recovery is armed. CASCADE so deleting the auth user reaps it.
    account_id   uuid not null references auth.users(id) on delete cascade,
    -- When the cooldown was armed (the magic-link-verified register-begin that started it).
    armed_at     timestamptz not null default now(),
    -- When the cooldown elapses; a new passkey may be issued at/after this instant (spec §5.4).
    expires_at   timestamptz not null,
    -- Set when the recovery is aborted (by the owner via the email cancel link or in-app). A
    -- canceled-and-still-fresh recovery BLOCKS re-arming until it expires (so a cancel cannot be
    -- trivially walked around) — see passkey-register-begin.
    canceled_at  timestamptz,
    -- The unguessable secret carried in the (deferred) email cancel link; passkey-recovery-cancel
    -- matches on it to abort without a session. UNIQUE so a token maps to exactly one recovery.
    cancel_token text not null unique
);

-- Find the latest recovery row for an account (status read, arm/cancel resolution).
create index if not exists webauthn_recovery_account_id_idx
    on public.webauthn_recovery (account_id);

comment on table public.webauthn_recovery is
    'ADR-0017 §2.5 / passkey design spec §5.4 — armed recovery cooldown. At most one active row per account (a new arm clears/replaces prior rows). armed_at/expires_at bound the 6h window (RECOVERY_COOLDOWN_SECONDS); cancel_token backs the one-tap cancel; canceled_at marks an abort. Deny-all RLS: service-role edge functions only.';

-- ---------------------------------------------------------------------------
-- RLS — enable on both, deny-all (NO anon/authenticated policy). The service role bypasses
-- RLS, so the passkey edge functions are the only readers/writers; the publishable-key client
-- and signed-in JWTs can never touch these tables directly. Mirrors migration 0037 and the
-- deny-all + RPC-door model used across the schema (data-model.md §2).
-- ---------------------------------------------------------------------------
alter table public.webauthn_account_state enable row level security;
alter table public.webauthn_recovery      enable row level security;
