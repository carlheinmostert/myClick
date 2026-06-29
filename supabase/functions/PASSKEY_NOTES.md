# Passkey edge functions — implementation notes

Companion notes for the four passkey functions (ADR-0017, `docs/superpowers/specs/2026-06-26-authentication-passkey-design.md`). Slices A/B/C only. Read alongside the per-function header comments.

## Table of contents

1. [Functions and their auth posture](#1-functions-and-their-auth-posture)
2. [The session-mint method (spec §8)](#2-the-session-mint-method-spec-8)
3. [What is version-sensitive (tomorrow's spike)](#3-what-is-version-sensitive-tomorrows-spike)
4. [Library + environment](#4-library--environment)
5. [Request / response contract](#5-request--response-contract)

## 1. Functions and their auth posture

| Function | verify_jwt | Caller state |
|---|---|---|
| `passkey-register-begin` | true | signed in (adding a passkey) |
| `passkey-register-finish` | true | signed in |
| `passkey-login-begin` | false | signed out |
| `passkey-login-finish` | false | signed out (mints the session) |

All four run with the **service-role** key (auto-injected as `SUPABASE_SERVICE_ROLE_KEY`), which bypasses RLS — that is how they reach the deny-all `webauthn_credential` / `webauthn_challenge` tables (migration 0037). The register pair additionally resolves the caller from the bearer JWT via `auth.getUser(jwt)`; "signed out" login functions are still gated by a verified WebAuthn assertion, not left open.

## 2. The session-mint method (spec §8)

Chosen approach = spec §8 **option 1** (admin-generated token exchanged by the client):

1. `passkey-login-finish` verifies the assertion (origin = RP ID, challenge match, signature against the stored public key, sign-counter monotonicity).
2. It calls service-role `auth.admin.generateLink({ type: 'magiclink', email })` and reads `properties.hashed_token` off the response.
3. It returns `{ token_hash, type: "email" }` to the device. **No email is sent** — `generateLink` only *generates* the link/OTP; we consume the hashed token programmatically.
4. The device exchanges it with the standard client call `supabase.auth.verifyOtp({ type: .email, tokenHash: token_hash })`, yielding a **genuine, refreshable** GoTrue session (access + refresh tokens the SDK persists and auto-refreshes).

Why not a hand-rolled JWT: a custom-signed JWT is a ~1-hour token with no real refresh. `verifyOtp` gives a first-class session, which is what the spec demands ("not just a 1-hour custom JWT"). The email is already proven by the passkey, so this is not a second factor — just the GoTrue-supported way to convert a server-verified identity into a session.

## 3. What is version-sensitive (tomorrow's spike)

Confirm against the **then-current GoTrue / supabase-js + supabase-swift** at execution:

- **`generateLink` response field.** We read `linkData.properties.hashed_token`. If the field name/shape moved, adjust. (As of supabase-js v2 / GoTrue 2026-06 this is correct.)
- **`verifyOtp` on iOS.** The Swift call is `auth.verifyOTP(email:token:type:)` for a 6-digit OTP, but for the **token hash** path it is `auth.verifyOTP(tokenHash:type:)`. PasskeyService uses the `tokenHash:` overload. Confirm supabase-swift 2.48.0 exposes it (the JS equivalent is `{ token_hash, type: 'email' }`). If the installed Swift SDK lacks a `tokenHash:` overload, the fallback is to have login-finish return the `action_link` URL and feed it to `auth.session(from:)` (the existing magic-link exchange path) — same session result, different plumbing.
- **`admin.listUsers` paging in login-begin.** Email→account resolution pages `admin.listUsers`. Fine pre-launch (tiny user counts); swap for a server-side email filter if/when GoTrue exposes one.
- **`@simplewebauthn/server@^11` `registrationInfo.credential` shape.** v11 nests the new credential under `registrationInfo.credential` (`.id`, `.publicKey`, `.counter`). A major-version bump may move these.

## 4. Library + environment

- WebAuthn verification: **`npm:@simplewebauthn/server@^11`** (maintained, audited). Imported via the Deno `npm:` specifier — no bundling step.
- RP config is centralised in `_shared/passkey.ts`: `RP_ID = "myclick.camera"` (the **forever** RP id — never change it), `RP_NAME = "myClick"`, `EXPECTED_ORIGIN = ["https://myclick.camera"]`.
- Env vars used: `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` (both auto-injected on deploy). No secrets are committed.

## 5. Request / response contract

### `passkey-register-begin` (auth: Bearer session JWT)
- Request: `POST {}` (empty body)
- Response 200: `PublicKeyCredentialCreationOptionsJSON` (from `@simplewebauthn/server`) — has `challenge`, `rp`, `user`, `pubKeyCredParams`, `excludeCredentials`, `authenticatorSelection`.
- 401 `{ error }` if not signed in.

### `passkey-register-finish` (auth: Bearer session JWT)
- Request: `POST { "attestation": RegistrationResponseJSON, "label"?: string }`
- Response 200: `{ "ok": true }`
- 400 `{ error }` verification failed / no live challenge; 401 not authenticated.

### `passkey-login-begin` (no auth)
- Request: `POST { "email": string }`
- Response 200: `PublicKeyCredentialRequestOptionsJSON` — has `challenge`, `allowCredentials`, `rpId`, `userVerification`. (Unknown email still returns well-formed options with empty `allowCredentials` — no account-existence leak.)
- 400 `{ error }` missing email.

### `passkey-login-finish` (no auth)
- Request: `POST { "assertion": AuthenticationResponseJSON }`
- Response 200: `{ "token_hash": string, "type": "email" }` — the device calls `verifyOtp(tokenHash:type:.email)` with these to obtain the session.
- 400 `{ error }` unknown credential / no challenge / counter regressed / verification failed.
