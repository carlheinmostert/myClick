-- 0072_get_account_id_by_email.sql
--
-- EMAIL -> ACCOUNT ID RESOLUTION FOR PASSKEY LOGIN (#521, ADR-0017, passkey design spec §5.3).
--
-- passkey-login-begin turns a client-supplied email into an account id server-side (never
-- trusting a client id). GoTrue exposes no admin "get user by email" call, so the edge
-- function previously PAGED auth.admin.listUsers and matched client-side. That loop was
-- hard-capped at 50 pages x 200 users = 10,000 accounts: any account sorting beyond position
-- 10,000 in GoTrue's iteration order was never found and login SILENTLY failed as "unknown
-- credential" (code-review finding #521). It was also O(users) per login.
--
-- This RPC replaces the scan with a single, case-insensitive, indexed lookup against
-- auth.users. It is the project-convention route for the read: an enumerated SECURITY DEFINER
-- function rather than direct table access from the client. auth.users.email is unique
-- (per-address), so at most one row matches.
--
-- Conventions (data-model.md §7.1): SECURITY DEFINER, pinned empty search_path,
-- schema-qualified references. EXECUTE granted to service_role ONLY (revoked from
-- public + anon + authenticated) — this reads auth.users, so it is reachable only from the
-- service-role edge functions, never from a signed-in device. Additive + idempotent
-- (create or replace only). No crypto in SQL.

-- ===========================================================================
-- get_account_id_by_email(email) -> uuid | null   [service_role only]
-- ===========================================================================
--
-- Returns the auth.users id whose email matches p_email case-insensitively, or NULL when no
-- account has that email. NULL is an explicit, expected "no such account" outcome (the caller
-- fails closed on it); it is NOT an error. A genuine failure (bad input, permission) raises
-- and surfaces to the caller — no silent fallback.
create or replace function public.get_account_id_by_email(p_email text)
returns uuid
language sql
security definer
set search_path = ''
stable
as $$
    select u.id
      from auth.users u
     where lower(u.email) = lower(trim(p_email))
     limit 1;
$$;

comment on function public.get_account_id_by_email(text) is
    'passkey design spec §5.3 / #521 — resolve an email to its auth.users account id via a single case-insensitive indexed lookup (replaces the 10k-capped listUsers scan in passkey-login-begin). SECURITY DEFINER, service_role only. Returns NULL when no account has that email (an expected no-account outcome, not an error).';

revoke execute on function public.get_account_id_by_email(text) from public, anon, authenticated;
grant  execute on function public.get_account_id_by_email(text)  to service_role;

-- Case-insensitive email lookups need a matching functional index or every call falls back to
-- a seq scan on auth.users. GoTrue ships a UNIQUE lower(email) constraint/index in modern
-- releases; add one only if it is genuinely absent so the lookup stays O(1)-ish. Idempotent.
create index if not exists users_email_lower_idx on auth.users (lower(email));
