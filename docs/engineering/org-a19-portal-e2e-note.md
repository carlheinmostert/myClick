# Organisation console A19 — portal E2E (branch note)

## Table of contents

1. [What landed](#1-what-landed)
2. [How to run](#2-how-to-run)
3. [Empirical leftovers](#3-empirical-leftovers)

---

## 1. What landed

Feature branch `feat/org-a19-portal-e2e` (cut from A20 tip):

- **playwright-core** fenced under `tests/portal/` (own `package.json`).
- **`web/console/env.js`** (~6-line hook, no-op unless `__MYCLICK_PORTAL_E2E__`).
- **Test auth door** via token_hash + `injectSession` (same GoTrue exchange as passkey finish).
- **Migration `0126`** — `organisation.is_test_rig`.
- **RPCs** — `mark_test_organisation`, `reset_test_organisation` (service_role, fail-closed).
- **`RESEND_ENDPOINT`** is read by `email-core.mjs` / `email.ts`, but **nothing in this repository
  sets it**, and nothing ever did: it is a Supabase secret nobody has applied, so every deployment —
  staging included — falls through to the production default and posts to **real Resend**. There is
  no staging override, and this line previously implied there was. A **reserved-name guard** in both
  request builders now refuses any recipient under an RFC 6761 / RFC 2606 reserved name (`.test`,
  `.invalid`, `.example`, `.localhost`, `example.com` / `.net` / `.org`, and anything beneath them)
  before a request is shaped, so an undeliverable test address fails loud and terminally instead of
  hard-bouncing against the sending domain; the rig's invented addresses moved to Resend's sandbox
  (`delivered+<label>@resend.dev`).
- **GHA** `.github/workflows/portal-e2e.yml` — smoke always; live when staging secrets set.

Depends on #1155 (A23 console), #1157 (A21 overlap), #1158 (A20 invite journey).

## 2. How to run

See [`tests/portal/README.md`](../../tests/portal/README.md).

## 3. Empirical leftovers

- Local `verifyOtp` against GoTrue can be finicky; fail-loud if refused.
- Virtual authenticator vs RP (`myclick.camera`) not wired; `PORTAL_WEBAUTHN=1` fails loud.
- Per-case DB reset under GoTrue: org reset covers org state; account/world reset stays A-B rig.
- 39-check artifact not ported; cases grow as a small repository instead.
