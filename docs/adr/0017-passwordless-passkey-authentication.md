# ADR 0017 — Passwordless, email-anchored authentication: passkeys primary, magic-link recovery, no social identity providers

*Status: Accepted (2026-06-26). Records the authentication direction decided with Carl on 2026-06-26. The account is identified by email; the primary credential is a passkey (WebAuthn/FIDO2); email magic-link is the recovery and bootstrap path; there are no third-party or social identity providers and no Sign in with Apple. Face ID is the passkey's local user-verification gesture, not a server factor. Supersedes the email + password default currently shipped (see [AuthService.swift](../../ios/MyClick/Backend/AuthService.swift), `signInPassword` / `signUpPassword`). The executable detail lives in the companion spec, [docs/superpowers/specs/2026-06-26-authentication-passkey-design.md](../superpowers/specs/2026-06-26-authentication-passkey-design.md). Relates to [ADR-0003](0003-open-source-posture-private-working-public-mirror.md) (no third-party SDKs, open-source posture), [ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md) and the Secure-Enclave key story (the E2EE biometric vault is a separate recovery rail from login), and the data model's account-as-principal section ([data-model.md](../data-model.md)). The normative challenge / assertion / session-mint flow is owed a `PROTOCOL.md` section before code lands (protocol spec first, code second).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 Email is the account spine; passkeys hang off it](#21-email-is-the-account-spine-passkeys-hang-off-it)
   - [2.2 Passkey is the primary credential; magic-link is recovery](#22-passkey-is-the-primary-credential-magic-link-is-recovery)
   - [2.3 No social identity providers, and no Sign in with Apple](#23-no-social-identity-providers-and-no-sign-in-with-apple)
   - [2.4 Face ID is the passkey's local gesture, not a server factor](#24-face-id-is-the-passkeys-local-gesture-not-a-server-factor)
   - [2.5 Optional app-open lock (separate from login)](#25-optional-app-open-lock-separate-from-login)
3. [Honest limits](#3-honest-limits)
4. [Alternatives considered and rejected](#4-alternatives-considered-and-rejected)
5. [Consequences](#5-consequences)
6. [References](#6-references)

## 1. Context

myClick's entire thesis is that the company holding the servers cannot decrypt anything sensitive. The login mechanism does **not** change that guarantee — children's faces, embeddings, and the recognition roster are protected by the Secure Enclave + E2EE + iCloud Keychain layer regardless of how a human signs in. So the choice of login method is an **account-security, login-UX, and roadmap** decision, not a privacy-architecture one. It is worth stating that plainly, because "we are security-focused, so we should use the strongest login" optimises the wrong layer; the crown jewels are already protected one layer down.

What ships today is **email + password (primary)** and **email magic-link (secondary)**, both on Supabase GoTrue. The account is already email-anchored: `account.id := auth.uid()`, and the magic-link deep-link plumbing (`myclick://login-callback`) already exists. There is no Sign in with Apple, no passkey code, and no associated-domains configuration in the app.

We are pre-launch — the cheapest moment to set the default. Email + password is the weakest of the available options and should not be the default we launch on.

## 2. Decision

### 2.1 Email is the account spine; passkeys hang off it

The account is **identified by email** for humans, and bound to an **immutable account UUID** (`auth.users.id`) underneath. A passkey is a public/private keypair; the private half never leaves the Secure Enclave / iCloud Keychain, and the server stores the **public** half as a credential row linked to the account UUID — **not** to the email string, so a future email change never orphans a credential. One account has **many** passkeys (one per platform/ecosystem). Email is the durable human identifier and the recovery channel; the passkey is the key to the door.

### 2.2 Passkey is the primary credential; magic-link is recovery

The primary sign-in is a **passkey** (WebAuthn/FIDO2), invoked by Face ID. **Email magic-link is kept as the recovery and bootstrap path** — it already exists, and passkeys' one genuine weak spot is account recovery, so we keep the rail we have rather than build a new one. The realistic end state is **passkey primary + magic-link recovery**, not a rip-and-replace. **Passwords are removed entirely — not even a hidden path** (decided 2026-06-26): the only ways in are a passkey or email magic-link.

### 2.3 No social identity providers, and no Sign in with Apple

No Google / Facebook / LinkedIn / etc. social logins, and **no Sign in with Apple**.

- **App Store rule.** Guideline 4.8 only forces a Sign-in-with-Apple-equivalent option when an app offers a *third-party or social* login to set up the account. A purely **first-party** account system (our own email + passkeys) never triggers 4.8. SiwA is only ever a counterweight to social logins; with none offered, it is not required.
- **Brand.** [ADR-0003](0003-open-source-posture-private-working-public-mirror.md) and the founding brief commit us to no third-party SDKs, no trackers, and a "what we store" page that is short *by design*. Every social login is exactly such a third party — and "Sign in with Facebook" on an app whose pitch is protecting children's faces from strangers detonates the positioning.
- **Passkeys dissolve the tribalism.** The reason users ask for "their favourite identity provider" is to avoid a new password and get one-tap signup. Passkeys deliver both with **no** identity provider at all: an Apple user authenticates through iCloud Keychain, an Android user through Google Password Manager, a cross-platform user through 1Password — nobody picks a tribe, and we integrate zero IdPs. There is even a schools angle: the shared `marketing@school` model is better served by first-party email than by SiwA, which would chain the school account to one person's personal Apple ID.

### 2.4 Face ID is the passkey's local gesture, not a server factor

Face ID is **already** how a passkey is used: iOS presents it to unlock the private key in the Secure Enclave. It is a **local gate** — the server never receives "Face ID passed", only a cryptographic signature — so there is nothing for an attacker to replay, and it is fully consistent with the on-device-first posture. It is **distinct** from the app's own MobileFaceNet child-recognition pipeline (different sensor path, different purpose, never touches the recognition model); copy must keep the two separate so no one reads "the app logs me in by recognising my face." If Face ID fails (mask, bad scan) it falls back to the device passcode, which still unlocks the passkey — no lockout.

### 2.5 Optional app-open lock (separate from login)

Independently of login, an **optional app-open Face ID lock** (Apple's LocalAuthentication, `evaluatePolicy`) re-checks Face ID when the app is foregrounded, so someone who picks up an already-unlocked phone cannot browse the Clicks and rosters. This is not authentication — it is a privacy gate on a sensitive app — and is a separate, optional toggle.

## 3. Honest limits

Stated in the brand's honest-about-limits spirit, and to be reflected in copy:

- **Email recovery is the real security floor, and it caps the passkey's phishing-resistance.** If the recovery story is "prove control of the email, then enrol a new passkey," the account is only as strong as that inbox: whoever takes over the email can enrol their own passkey. This is an accepted industry trade (the alternative — no recovery — locks people out of their Clicks forever on a lost device), so the recovery flow is hardened (decided 2026-06-26): an existing passkey is required when one survives (that path has no delay); otherwise magic-link recovery arms a new-passkey issuance behind a **6-hour cooldown**, with all the account's devices and the email notified and a one-tap cancel/abort, so a momentary email compromise can be caught before a credential is minted.
- **Login recovery is not data recovery.** Email recovery returns you to the account *shell* — your Clicks and memberships. It does **not** recover the E2EE biometric material, which is escrowed in iCloud Keychain under Enclave keys on a separate rail. Two different recoveries; keep them distinct in product and copy.

## 4. Alternatives considered and rejected

- **Keep email + password as the default.** Rejected: weakest option, phishable, a password database to breach — wrong default to launch a security-focused product on.
- **Sign in with Apple as the default.** Rejected: lower engineering cost than passkeys, but it is one specific ecosystem ("tribal"), an Apple-identity dependency, worse for the shared-school-account model, and only ever needed as a counterweight to social logins we are not offering. Passkeys give the same passwordless, phishing-resistant property without locking to a vendor and without the IdP tribe.
- **Social / third-party identity providers (Google, Facebook, …).** Rejected: each is a third-party SDK and a data-sharing relationship — a direct contradiction of [ADR-0003](0003-open-source-posture-private-working-public-mirror.md) and the privacy brand — and would additionally force a SiwA-equivalent under Guideline 4.8.
- **Passkeys with no recovery path.** Rejected: a lost device or lost iCloud Keychain would orphan the account and its Click memberships. Email magic-link recovery is kept precisely to avoid this.

## 5. Consequences

- **Net-positive on brand and roadmap.** First-party email + passkey is the most private option, the only one with no tribe, and cross-platform by construction (clean fit for post-v1.0 Android and the web portal).
- **New engineering surface.** Requires a relying-party domain with an `apple-app-site-association` `webcredentials` entry, an associated-domains entitlement, a server-side credential store linked to `auth.users.id`, and an edge function that verifies the WebAuthn assertion and mints a Supabase session. The session-mint-from-a-custom-factor step is the one genuinely fiddly piece and is called out in the spec.
- **`PROTOCOL.md` owes a section.** The challenge / attestation / assertion / session-mint flow is a data-flow change and lands in `PROTOCOL.md` before code (protocol spec first, code second).
- **Test-rig ergonomics.** Passkeys are device/keychain-bound, which complicates the shared-credential `DevAccountSwitcher` multi-account-on-one-phone rig; the magic-link path is retained for that, with passkey testing done per-device.
- **Migration is cheap now.** Pre-launch, with few real accounts, existing email accounts can be offered passkey enrolment on next sign-in; password-as-default is removed.

## 6. References

- Companion spec (executable detail): [docs/superpowers/specs/2026-06-26-authentication-passkey-design.md](../superpowers/specs/2026-06-26-authentication-passkey-design.md)
- [ADR-0003 — Open-source posture / no third-party SDKs](0003-open-source-posture-private-working-public-mirror.md)
- [ADR-0013 — Roster key-wrapping via Secure-Enclave self-ECDH](0013-roster-key-wrapping-secure-enclave-self-ecdh.md)
- [data-model.md — account-as-principal](../data-model.md)
- Current implementation: [AuthService.swift](../../ios/MyClick/Backend/AuthService.swift), [SignInView.swift](../../ios/MyClick/Settings/SignInView.swift), [AuthSessionModel.swift](../../ios/MyClick/Backend/AuthSessionModel.swift), [MyClickApp.swift](../../ios/MyClick/MyClickApp.swift)
