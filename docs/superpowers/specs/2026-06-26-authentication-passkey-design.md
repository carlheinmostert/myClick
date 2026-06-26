# Spec — Authentication: passwordless, email-anchored, passkey-primary

*Design spec, 2026-06-26. The executable companion to [ADR-0017](../../adr/0017-passwordless-passkey-authentication.md), which records the decision and the rationale. This spec is what we build off when ready: the account/credential model, the registration / login / recovery flows, the server surface, the iOS surface, the migration, and a slice plan. Decision-level "why" lives in the ADR; this document is the "how".*

## Table of contents

1. [Goal and non-goals](#1-goal-and-non-goals)
2. [Where we are today](#2-where-we-are-today)
3. [The model: account, credential, recovery](#3-the-model-account-credential-recovery)
4. [Relying party: domain, AASA, entitlement](#4-relying-party-domain-aasa-entitlement)
5. [Flows](#5-flows)
   - [5.1 First account (bootstrap)](#51-first-account-bootstrap)
   - [5.2 Passkey registration](#52-passkey-registration)
   - [5.3 Passkey login](#53-passkey-login)
   - [5.4 Recovery (lost all passkeys)](#54-recovery-lost-all-passkeys)
   - [5.5 Passkey management](#55-passkey-management)
   - [5.6 Optional app-open lock](#56-optional-app-open-lock)
6. [Server surface](#6-server-surface)
7. [iOS surface](#7-ios-surface)
8. [The one fiddly piece: minting a session from a custom factor](#8-the-one-fiddly-piece-minting-a-session-from-a-custom-factor)
9. [Security posture and honest limits](#9-security-posture-and-honest-limits)
10. [Migration and the dev rig](#10-migration-and-the-dev-rig)
11. [Slice plan](#11-slice-plan)
12. [Resolved decisions](#12-resolved-decisions)

## 1. Goal and non-goals

**Goal.** Make the default sign-in **passwordless and phishing-resistant**: a passkey invoked by Face ID, on an account identified by email, with email magic-link as the recovery path. No passwords as a default, no social identity providers, no Sign in with Apple.

**Non-goals.** This spec does **not** touch the E2EE biometric vault, the recognition pipeline, or the Click group-key machinery — login is a separate layer and those guarantees are unchanged (see [ADR-0017 §1](../../adr/0017-passwordless-passkey-authentication.md)). It does not add MFA-as-a-product beyond what a passkey already is. It does not build a custom email sender (that is a Supabase dashboard config Carl owns).

## 2. Where we are today

Confirmed from the code (read-only audit, 2026-06-26):

- **Email + password (primary)** and **email magic-link (secondary)**, both Supabase GoTrue. Auth surface: [AuthService.swift](../../ios/MyClick/Backend/AuthService.swift) (`signInPassword`, `signUpPassword`, `signIn` OTP, `handle(url:)`). UI: [SignInView.swift](../../ios/MyClick/Settings/SignInView.swift).
- **Account is already email-anchored**: `account.id := auth.uid()`; provisioning runs `create_account` then the Slice-0 key bootstrap and Slice-1 first Click ([AuthSessionModel.swift](../../ios/MyClick/Backend/AuthSessionModel.swift), `refreshAndProvision`).
- **Magic-link deep-link already wired**: `myclick://login-callback` handled in [MyClickApp.swift](../../ios/MyClick/MyClickApp.swift) `onOpenURL`.
- **No** Sign in with Apple, **no** passkey code, **no** associated-domains / AASA. The Supabase-swift dependency ships WebAuthn support the app does not call.
- Dev-only multi-account `DevAccountSwitcher` (compiled out of release) holds N accounts on one phone, each with its own Enclave key under a distinct keychain tag.

Implication: the **recovery rail already exists** (email magic-link), and the account model is already cleanly decoupled from the credential. The work is additive.

## 3. The model: account, credential, recovery

- **Account** — `auth.users` row. Identified by **email** for humans; bound to an **immutable UUID** (`auth.users.id`) underneath. Email is the recovery channel and may change; the UUID never does.
- **Credential (passkey)** — a new server table, one row per registered public key, linked to the account **UUID** (not the email). One account → **many** credentials (one per platform/ecosystem). WebAuthn's opaque, non-PII **user handle** is the account UUID — never the email.
- **Recovery** — email magic-link. Proves control of the inbox, then lets the user enrol a fresh passkey. Hardened per [§5.4](#54-recovery-lost-all-passkeys).

## 4. Relying party: domain, AASA, entitlement

Passkeys on iOS bind to a **relying-party identifier = a domain you control**. Required setup:

- **RP ID**: **`myclick.camera`** (locked 2026-06-26; already registered 2026-05-27). The RP ID must be stable for the life of the credentials, so this is the **forever** domain for passkeys regardless of which domain marketing fronts on — even if the brand later leads with a different domain, the passkey RP ID stays `myclick.camera` to avoid invalidating every credential.
- **`apple-app-site-association`** hosted at `https://myclick.camera/.well-known/apple-app-site-association` with a `webcredentials` section listing the app's `<TeamID>.<bundle-id>`.
- **Associated Domains entitlement** in the app: `webcredentials:myclick.camera`. Add to `ios/project.yml` (today it declares only the `myclick://` URL scheme).
- iOS API: `ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: "myclick.camera")` for both registration and assertion.

## 5. Flows

### 5.1 First account (bootstrap)

1. User enters **email**.
2. Verify control of the email via **magic-link** (existing path). On the returned session, `create_account` + key bootstrap run as today.
3. Immediately **prompt to create a passkey** ([§5.2](#52-passkey-registration)) so the next sign-in is one glance. Email-verified-but-no-passkey is a valid (if nudged) state.

### 5.2 Passkey registration

Pre-condition: an authenticated session (from bootstrap, from an existing passkey, or from a recovery magic-link).

1. App requests a **registration challenge** from the server (edge function); server stores the challenge against the account UUID with a short TTL.
2. App calls `ASAuthorizationPlatformPublicKeyCredentialProvider.createCredentialRegistrationRequest(challenge:name:userID:)` — `userID` = account UUID, `name` = email (display only). Face ID prompt fires; the Enclave mints the keypair.
3. App returns the **attestation** to the server; the edge function verifies it (origin = RP ID, challenge matches), then **stores** `{credential_id, public_key, sign_count, transports, aaguid, label, created_at}` linked to the account UUID.
4. UI confirms the passkey is registered.

### 5.3 Passkey login

1. App requests an **assertion challenge** from the server.
2. App calls the platform credential provider's assertion request; Face ID unlocks the private key; the Enclave signs the challenge.
3. App sends the **assertion** to the edge function, which: looks up the credential by `credential_id`, **verifies the signature** against the stored public key, checks the **sign counter** moves forward (clone-detection), then **mints a Supabase session** ([§8](#8-the-one-fiddly-piece-minting-a-session-from-a-custom-factor)).
4. App stores the session (Supabase SDK Keychain persistence + auto-refresh, as today) and runs `refreshAndProvision` (idempotent).

In the common case the session persists across launches, so a returning user is already signed in and rarely sees even the passkey prompt — it surfaces mainly on a new device or after sign-out.

### 5.4 Recovery (lost all passkeys)

Trigger: user on a device with no passkey (new ecosystem, lost iCloud Keychain).

1. **Email magic-link** to the account email (existing path).
2. On the returned session, **before** issuing a new passkey, run the hardening gate:
   - If the account **still has a registered passkey elsewhere**, require it instead — recovery is for the genuinely-lost case, not a convenient bypass, and that path needs **no** cooldown (the user proves possession of an existing credential).
   - Otherwise (no passkey survives), **arm** the recovery and start a **6-hour cooldown** before a new passkey may be issued. The magic-link verifies the inbox but does **not** immediately mint a credential — the 6 hours is a deliberate window during which a momentary email compromise can be caught.
   - On arming, **notify all the account's devices and the account email** that a recovery is in progress, with a one-tap **cancel/abort** (the legitimate owner, seeing an unexpected recovery, kills it — which is what makes the delay protective rather than mere friction).
3. After the 6-hour cooldown elapses with no cancellation, prompt to **enrol a new passkey** ([§5.2](#52-passkey-registration)).

Honest-limits note (carry into copy): email recovery is the security floor — the account is only as strong as the inbox (see [ADR-0017 §3](../../adr/0017-passwordless-passkey-authentication.md)). And recovery restores the **account shell**, not the E2EE biometric vault (separate iCloud-Keychain rail).

### 5.5 Passkey management

A Settings surface listing registered passkeys (label, platform, last-used), with **add** ([§5.2](#52-passkey-registration)) and **remove**. Guardrail: warn before removing the **last** passkey (leaves email magic-link as the only way in).

### 5.6 Optional app-open lock

Independent of login: an optional toggle that runs `LAContext.evaluatePolicy(.deviceOwnerAuthentication)` when the app is foregrounded, gating the Clicks/rosters behind a glance on a borrowed/unlocked phone. Not authentication; a privacy gate. Fallback to device passcode is automatic.

## 6. Server surface

- **New table** `webauthn_credential`: `id`, `account_id` (FK → `auth.users.id`), `credential_id` (unique), `public_key`, `sign_count`, `transports`, `aaguid`, `label`, `created_at`, `last_used_at`. RLS so an account sees only its own rows; writes only via the edge functions (service role), consistent with the no-direct-DB-access rule.
- **Challenge store**: short-TTL challenge rows (or KV) keyed by account UUID, for registration and assertion.
- **Edge functions** (Deno): `passkey-register-begin`, `passkey-register-finish`, `passkey-login-begin`, `passkey-login-finish`. Use a maintained WebAuthn verification library; verify origin = RP ID, challenge freshness, signature, and counter monotonicity.
- **Session mint**: see [§8](#8-the-one-fiddly-piece-minting-a-session-from-a-custom-factor).
- All consistent with [ADR-0003](../../adr/0003-open-source-posture-private-working-public-mirror.md) — these are first-party functions, no third-party auth SDK.

## 7. iOS surface

- **New** `PasskeyService` alongside [AuthService.swift](../../ios/MyClick/Backend/AuthService.swift), wrapping `ASAuthorizationPlatformPublicKeyCredentialProvider` for registration and assertion, talking to the four edge functions.
- [SignInView.swift](../../ios/MyClick/Settings/SignInView.swift) reworked: **passkey** is the primary button; **email magic-link** demoted to "Sign in another way / recover". **Password UI and the `signInPassword` / `signUpPassword` paths are removed entirely** — no hidden password path remains (resolved 2026-06-26).
- Associated-domains entitlement + AASA hosting ([§4](#4-relying-party-domain-aasa-entitlement)).
- Settings: passkey-management view ([§5.5](#55-passkey-management)) and the optional app-lock toggle ([§5.6](#56-optional-app-open-lock)).
- Reuse the existing session storage + `refreshAndProvision` ([AuthSessionModel.swift](../../ios/MyClick/Backend/AuthSessionModel.swift)) unchanged after the session is minted.

## 8. The one fiddly piece: minting a session from a custom factor

After the edge function verifies the WebAuthn assertion, it must hand the app a **Supabase session** for that account. Supabase has no first-class "passkey is my primary factor" path, so the verification happens in our edge function and we mint the session ourselves. Approaches, in preference order — **confirm against the then-current Supabase/GoTrue version at execution**:

1. **Admin-generated link/token for the verified account** (service role) exchanged by the app for a session — cleanest if the admin API exposes it.
2. **Short-lived custom JWT** signed with the project JWT secret in the edge function, used as the access token, with refresh handled through the standard session.
3. **Fallback**: treat the verified passkey as a second factor layered on a GoTrue session bootstrapped by email.

This is the single genuinely non-trivial integration point and the thing most likely to shift with Supabase versions; it gets a spike at the start of the build slice.

## 9. Security posture and honest limits

- Face ID is a **local** gate that unlocks the Enclave key; the server only ever sees a signature ([ADR-0017 §2.4](../../adr/0017-passwordless-passkey-authentication.md)). Distinct from the app's MobileFaceNet recognition.
- **Email recovery is the floor** and partially caps passkey phishing-resistance; harden the recovery flow ([§5.4](#54-recovery-lost-all-passkeys)).
- **Login recovery is not data recovery** — the E2EE biometric vault is a separate iCloud-Keychain rail.
- **`PROTOCOL.md` owes a section** (challenge / attestation / assertion / session-mint) before code — protocol spec first, code second.
- The new metadata at rest is minimal (public keys, counters, labels) and non-biometric; note it for the DPIA.

## 10. Migration and the dev rig

- **Pre-launch, cheap.** Existing email accounts are offered passkey enrolment on next sign-in; the password path is **removed entirely** (no hidden fallback). No data migration — credentials are additive, and any password already set simply becomes unused/unreachable.
- **Dev rig.** Passkeys are device/keychain-bound, which complicates `DevAccountSwitcher`'s shared-credential, many-accounts-on-one-phone model. Keep the **magic-link** path available for the rig; do passkey testing **per-device**. The two-user social-flow tests are unaffected (each account's Enclave keys are already distinct).

## 11. Slice plan

Tracer-bullet vertical slices, each independently shippable to staging:

- **Slice A — RP foundation.** RP domain is **`myclick.camera`** (locked); host its AASA `webcredentials`; add the associated-domains entitlement; `webauthn_credential` table + RLS + challenge store. No UI yet.
- **Slice B — Register a passkey.** `passkey-register-begin/finish` edge functions + `PasskeyService` registration + a Settings "Add passkey" affordance, on top of an existing session. Proves the Enclave round-trip and storage.
- **Slice C — Log in with a passkey.** `passkey-login-begin/finish` + session mint ([§8](#8-the-one-fiddly-piece-minting-a-session-from-a-custom-factor)) + `SignInView` passkey-primary. The spike on session-mint lives here.
- **Slice D — Recovery + management.** Hardened magic-link recovery ([§5.4](#54-recovery-lost-all-passkeys)) + passkey-management UI ([§5.5](#55-passkey-management)); remove password-as-default.
- **Slice E — Optional app-open lock.** LocalAuthentication toggle ([§5.6](#56-optional-app-open-lock)). Independent; can land any time.

`PROTOCOL.md` section lands with Slice A/C (before the crypto-bearing code).

## 12. Resolved decisions

All execution questions are now settled.

1. ~~**RP domain.**~~ **Resolved 2026-06-26: `myclick.camera`** (already registered). This is the forever RP ID; it stays fixed even if marketing later fronts on a different domain.
2. ~~**Session-mint mechanism.**~~ **Approach signed off 2026-06-26 (Carl):** proceed with the preference-ordered options in [§8](#8-the-one-fiddly-piece-minting-a-session-from-a-custom-factor), settling the exact method via the Slice-C spike against the then-current Supabase version.
3. ~~**Keep a password path?**~~ **Resolved 2026-06-26: no.** Password is removed entirely — not even a hidden path. The only ways in are a passkey or email magic-link (recovery). See [§2](#3-the-model-account-credential-recovery) and [§10](#10-migration-and-the-dev-rig).
4. ~~**Recovery cooldown.**~~ **Resolved 2026-06-26: 6 hours.** When no passkey survives, magic-link recovery arms a new-passkey issuance behind a **6-hour cooldown** with notify-all-devices and a cancel/abort. See [§5.4](#54-recovery-lost-all-passkeys).
