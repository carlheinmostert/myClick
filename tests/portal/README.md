# Portal E2E (A19)

Playwright-core automation for the Organisation console, fenced under `tests/portal/` so the dependency never rides the iOS app or the repo root.

## Table of contents

1. [What it covers](#1-what-it-covers)
2. [Auth](#2-auth)
3. [Safe writes](#3-safe-writes)
4. [Local run](#4-local-run)
5. [CI](#5-ci)
6. [Adding a case](#6-adding-a-case)

---

## 1. What it covers

Cases under `cases/`:

- **signin-overview** — test-door sign-in, open the test Organisation, assert three cards (Licenses / Members / Audit log), no cohort UI, dashboard RPC returns one row.
- **invite-mint-revoke** — Members → Invite modal → mint bare address → status `Invited` (A32 shortened the vocabulary; the date moved into Comment) → cancel → DB `invitation_cancelled`.
- **licence-allocate-return** — allocate Photographer to self and take it back, which since A35 is the SAME BUTTON pressed twice: the licence column is two toggles, neither pressed is no licence, and pressing the seat a row holds releases it. Skips loud on either of the two staging conditions it cannot fix: `SKIP_NO_SEATS` until the test org has spare seats, and `SKIP_HELD_ELSEWHERE` when the account already holds a photographer seat in ANOTHER Organisation — `assign_licence` refuses a second one whoever is paying for it, and `reset_test_organisation` only clears seats in the test Organisation. The skip names the Organisation and the product; take the seat back by hand and re-run.

Against the A23 three-card IA (invite modal Members-only, audit log, no cohort UI, A20 no-account invite status) and the A30 Members table (one row of text per licence: six columns, short status words, the licence column two `aria-pressed` toggles rather than a menu or a radio panel).

## 2. Auth

Default: **test door** — `scripts`-style `generate_link` token_hash + `web/console/env.js` hook → `verifyOtp` (same ticket exchange as `passkey-login-finish`).

Virtual authenticator is not the default: server RP ID / origin is locked to `myclick.camera`. Set `PORTAL_WEBAUTHN=1` only once a seeded credential path exists; today that path fails loud on purpose.

## 3. Safe writes

- Own Organisation named `PORTAL_TEST_ORG_NAME` (default `A19 Portal E2E`).
- Flagged via `mark_test_organisation` (founder must be `account.is_test_rig`).
- Reset via `reset_test_organisation` (fail-closed unless `organisation.is_test_rig`).

Do not point `PORTAL_ADMIN_EMAIL` at a real school admin.

## 4. Local run

One command once deps and secrets are set:

```bash
cd tests/portal && npm test
```

First time / CI-shaped setup:

```bash
cd tests/portal
npm install          # installs playwright-core + Chromium
npm run test:smoke   # harness / env.js checks only

# Live against staging (admin must be is_test_rig):
export PORTAL_SUPABASE_URL=https://….supabase.co
export PORTAL_SUPABASE_SERVICE_ROLE_KEY=…
export PORTAL_ADMIN_EMAIL=…          # is_test_rig account
# optional: PORTAL_SUPABASE_ANON_KEY=…  (else service_role is used as apikey)
# optional: PORTAL_BASE_URL=http://127.0.0.1:4177  (default; serves web/)
# optional: PORTAL_TEST_ORG_NAME="A19 Portal E2E"
npm test
```


Migration `0126` + canonical `mark_test_organisation` / `reset_test_organisation` must be applied on the target before live cases pass.

Email: edge `RESEND_ENDPOINT` may point at a fake on staging; production default stays real Resend.

## 5. CI

`.github/workflows/portal-e2e.yml`:

- Triggers on every `pull_request` and on `push` to `staging` (and `main`, same pattern as other repo gates).
- The workflow file must exist **on the `staging` branch** for `push` to `staging` to run it — landing only on an integ branch is not enough.
- Always runs harness smoke.
- Runs live cases when repository secrets `PORTAL_SUPABASE_URL`, `PORTAL_SUPABASE_SERVICE_ROLE_KEY`, and `PORTAL_ADMIN_EMAIL` are set (Carl allowed GHA to hold a staging secret).

No production deploy from this workflow. Add new cases under `tests/portal/cases/` and register them in `run.mjs` — do not invent a second harness.

## 6. Adding a case

1. Add `cases/<name>.mjs` exporting `{ name, run }`.
2. Register it in `run.mjs` `CASES`.
3. Reset at the start of `run` via `ensureOrg` (already resets).
4. Assert screen and at least one RPC/DB fact. Fail loud; no silent skip. A case may skip ONLY on a staging condition it cannot fix and must not paper over, by throwing a message carrying a `SKIP_<REASON>` marker that says what an operator has to do — `run.mjs` matches any of them. There are two today: `SKIP_NO_SEATS` and `SKIP_HELD_ELSEWHERE`.
